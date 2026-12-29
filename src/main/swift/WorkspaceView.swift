import SwiftUI
import AppKit

extension EnvironmentValues {
    @Entry var workspaceMotionActive = true
}

struct Ink {
    let dark: Bool
    var paper: Color { dark ? Color(white: 0.114) : .white }
    var side: Color { dark ? Color(white: 0.145) : Color(red: 0.969, green: 0.969, blue: 0.960) }
    var text: Color { dark ? Color(white: 0.93) : Color(red: 0.156, green: 0.156, blue: 0.146) }
    var muted: Color { text.opacity(dark ? 0.68 : 0.66) }
    var line: Color { text.opacity(0.10) }
    var green: Color { dark ? .mint : Color(red: 0.05, green: 0.47, blue: 0.32) }
    var blue: Color { dark ? .cyan : Color(red: 0.1, green: 0.39, blue: 0.63) }
}

struct HoverRow: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, selected: selected)
    }
    private struct HoverBody: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.08 : selected ? 0.063 : 0),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle()).onHover { hovering = $0 }
        }
    }
}

struct MenuChoice {
    let title: String
    var icon: String? = nil
    var destructive = false
    var busy = false
    var selected = false
    var count: Int? = nil
    let perform: () -> Void
}

struct WorkspaceMenu {
    let title: String
    let width: CGFloat
    let items: [MenuChoice]
    var pinnedCount = 0
    var point: CGPoint? = nil
    var height: CGFloat {
        let separated = pinnedCount > 0 && items.count > pinnedCount
        return 12 + (separated ? 11 : 0) + CGFloat(min(items.count, pinnedCount + 9)) * 32
    }

    func origin(button: CGRect, in size: CGSize) -> CGPoint {
        let anchor = point.map { CGRect(origin: CGPoint(x: button.minX + $0.x, y: button.minY + $0.y), size: .zero) } ?? button
        let below = anchor.maxY + 6
        let above = anchor.minY - 6 - height
        let y = below + height <= size.height - 8 ? below : above
        return CGPoint(x: max(8, min(anchor.minX, size.width - width - 8)),
                       y: max(8, min(y, size.height - height - 8)))
    }

    static func handle(_ key: KeyEquivalent, cursor: inout Int?, selected: Int?, count: Int,
                       close: (Int?) -> Void) -> KeyPress.Result {
        let index = cursor ?? selected
        switch key {
        case .upArrow: cursor = max(0, (index ?? count) - 1)
        case .downArrow: cursor = min(count - 1, (index ?? -1) + 1)
        case .space, .return: close(index)
        case .escape, .tab: close(nil)
        default: return .ignored
        }
        return .handled
    }
}

private struct MenuAnchor: PreferenceKey {
    struct Presentation {
        let anchor: Anchor<CGRect>
        let menu: WorkspaceMenu
        let dismiss: () -> Void
    }
    static let defaultValue: Presentation? = nil
    static func reduce(value: inout Presentation?, nextValue: () -> Presentation?) {
        value = nextValue() ?? value
    }
}

extension View {
    func workspaceMenu(_ menu: WorkspaceMenu?, dismiss: @escaping () -> Void) -> some View {
        anchorPreference(key: MenuAnchor.self, value: .bounds) { anchor in
            menu.map { MenuAnchor.Presentation(anchor: anchor, menu: $0, dismiss: dismiss) }
        }
    }

    fileprivate func menuLayer() -> some View {
        overlayPreferenceValue(MenuAnchor.self) { presentation in
            if let presentation {
                GeometryReader { bounds in
                    let menu = presentation.menu
                    let origin = menu.origin(button: bounds[presentation.anchor], in: bounds.size)
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: presentation.dismiss)
                    MenuPanel(menu: menu, dismiss: presentation.dismiss)
                        .offset(x: origin.x, y: origin.y)
                        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                            presentation.dismiss()
                        }
                }
            }
        }
    }
}

struct MenuTrigger<Label: View>: View {
    let title: String
    var width: CGFloat? = nil
    var pinnedCount = 0
    let choices: () -> [MenuChoice]
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    private var menu: WorkspaceMenu {
        let items = choices()
        // Icon menus reserve the panel insets, row padding, icon and spacing.
        let horizontalInsets: CGFloat = 12 + 20 + 18 + 8 + 8 + 4
        let fitted = width ?? (items.map {
            ceil(($0.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width)
        }.max() ?? 0) + horizontalInsets
        return WorkspaceMenu(title: title, width: fitted, items: items, pinnedCount: pinnedCount)
    }

    @State private var expanded = false
    @FocusState private var focused: Bool

    var body: some View {
        Button { expanded = true } label: { label() }
            .focused($focused)
            .accessibilityLabel(title)
            .workspaceMenu(expanded && enabled ? menu : nil) {
                expanded = false
                focused = true
            }
            .onChange(of: enabled) { if !enabled { expanded = false } }
            .onDisappear { expanded = false }
    }
}

private struct MenuPanel: View {
    let menu: WorkspaceMenu
    let dismiss: () -> Void
    @State private var cursor: Int?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var selected: Int? { menu.items.firstIndex(where: \.selected) }

    private func close(_ index: Int?) {
        dismiss()
        if let index { menu.items[index].perform() }
    }

    var body: some View {
        ScrollViewReader { proxy in
            let start = min(menu.pinnedCount, menu.items.count)
            VStack(spacing: 0) {
                ForEach(0..<start, id: \.self) { index in row(index) }
                if menu.items.count > start {
                    if start > 0 {
                        ink.line.frame(height: 1).padding(.horizontal, 10).padding(.vertical, 5)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(start..<menu.items.count, id: \.self) { index in row(index).id(index) }
                        }
                    }
                    .frame(height: CGFloat(min(menu.items.count - start, 9)) * 32)
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .padding(6).frame(width: menu.width)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ink.dark ? ink.side : ink.paper)
                    .shadow(color: .black.opacity(ink.dark ? 0.34 : 0.16), radius: 11, y: 4)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear {
                focused = true
                if let selected, selected >= start { proxy.scrollTo(selected) }
            }
            .onChange(of: cursor) { _, index in
                if let index, menu.items.count > start { proxy.scrollTo(max(start, index)) }
            }
            .onKeyPress { event in
                WorkspaceMenu.handle(event.key, cursor: &cursor, selected: selected,
                                     count: menu.items.count, close: close)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(menu.title)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
    }

    private func row(_ index: Int) -> some View {
        let item = menu.items[index]
        return Button { close(index) } label: {
            HStack(spacing: 8) {
                if item.busy {
                    ActivityDots().frame(width: 18).foregroundStyle(ink.muted)
                } else if let icon = item.icon {
                    Image(systemName: icon).frame(width: 18).foregroundStyle(item.destructive ? Color.red : ink.muted)
                }
                Text(verbatim: item.title).font(.system(size: 14, weight: item.selected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let count = item.count {
                    Text(verbatim: String(count)).font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(ink.muted).fixedSize()
                }
                if selected != nil {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        .frame(width: 14).opacity(item.selected ? 1 : 0).accessibilityHidden(true)
                }
            }
            .foregroundStyle(item.destructive ? Color.red : ink.text)
            .padding(.leading, 8).padding(.trailing, 12).frame(height: 32)
        }
        .buttonStyle(HoverRow(selected: (cursor ?? selected) == index))
        .focusable(false).help(item.title)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.count.map { ui("\($0) 项", "\($0) items") } ?? "")
        .accessibilityAddTraits(item.selected ? .isSelected : [])
    }
}

struct SidebarToggle: View {
    // Keep the window controls clear and reserve one toolbar gap after the button.
    static let leading: CGFloat = 92
    static let width: CGFloat = 30
    static let extraInset = leading + width + 10 - 24

    @Binding var visible: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button { visible.toggle() } label: {
            Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
                .foregroundStyle(Ink(dark: scheme == .dark).muted).frame(width: Self.width, height: 28)
        }.buttonStyle(HoverRow()).help(ui("切换侧栏  ⌃⌘S", "Toggle sidebar  ⌃⌘S")).accessibilityLabel(ui("切换侧栏", "Toggle sidebar"))
    }
}

private extension EnvironmentValues {
    @Entry var collapsedSidebar: Binding<Bool>?
    @Entry var toolbarLoading = false
}

struct WorkspaceToolbar<Content: View>: View {
    @Environment(\.collapsedSidebar) private var collapsedSidebar
    @Environment(\.toolbarLoading) private var loading
    var horizontalInset: CGFloat = 24
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) {
            if let collapsedSidebar {
                SidebarToggle(visible: collapsedSidebar)
                    .overlay(alignment: .bottom) {
                        if loading { ActivityDots().foregroundStyle(.secondary).offset(y: 10) }
                    }
            }
            content()
        }
        .frame(minHeight: 34)
        .padding(.leading, collapsedSidebar == nil ? horizontalInset : SidebarToggle.leading)
        .padding(.trailing, horizontalInset).padding(.top, 16).padding(.bottom, 12)
    }
}

struct WorkspaceAction: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        let ink = Ink(dark: scheme == .dark)
        let prominent = primary && enabled
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(prominent ? ink.paper : enabled ? ink.text : ink.muted)
            .padding(.horizontal, 13).frame(height: 34)
            .background(prominent ? ink.text : ink.text.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.72 : enabled ? 1 : 0.72)
            .contentShape(Rectangle()).fixedSize()
    }
}

struct LoadingBrowser: PreferenceKey {
    static let defaultValue: Page? = nil
    static func reduce(value: inout Page?, nextValue: () -> Page?) {
        value = nextValue() ?? value
    }
}

private struct SidebarHighlight: View {
    let namespace: Namespace.ID
    let selected: Bool
    var body: some View {
        if selected {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.primary.opacity(0.065))
                .matchedGeometryEffect(id: "selection", in: namespace)
                .allowsHitTesting(false)
        }
    }
}

struct SidebarItem: View {
    let item: Page
    let namespace: Namespace.ID
    let selected: Bool
    let available: Bool
    let loading: Bool
    let hint: String?
    let select: () -> Void
    let refresh: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let ink = Ink(dark: scheme == .dark)
        ZStack(alignment: .trailing) {
            Button(action: select) {
                HStack(spacing: 11) {
                    Image(systemName: item.symbol).frame(width: 19)
                    Text(item.title)
                    Spacer()
                }
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? ink.text : ink.text.opacity(0.75))
                .frame(height: 36).padding(.horizontal, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityActions {
                if available && hint != nil && !loading { Button(ui("刷新", "Refresh"), action: refresh) }
            }
            if let hint, available && (hovering || loading) {
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(ink.muted)
                        .frame(width: 28, height: 28).opacity(loading ? 0 : 1)
                        .overlay { if loading { ActivityDots() } }
                }
                .buttonStyle(HoverRow()).disabled(loading)
                .help(hint).accessibilityLabel(ui("刷新", "Refresh") + item.title).accessibilityHint(hint)
                .padding(.trailing, 5)
            }
        }
        .background(ink.text.opacity(hovering && available ? (selected ? 0.025 : 0.085) : 0),
                    in: RoundedRectangle(cornerRadius: 7))
        .background { SidebarHighlight(namespace: namespace, selected: selected) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .disabled(!available)
        .opacity(available ? 1 : 0.52)
    }
}

// Small surfaces keep their content in place while work continues.
struct ActivityDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive

    var body: some View {
        Group {
            if reduceMotion || !motionActive {
                dots(nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { tick in
                    dots(tick.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .frame(width: 20, height: 12)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(ui("处理中", "In progress"))
    }

    private func dots(_ time: Double?) -> some View {
        Canvas { context, _ in
            for i in 0..<3 {
                let phase = (time ?? 0) / 1.2 - Double(i) / 6
                let lift = time == nil ? 0 : max(0, sin(2 * .pi * phase))
                context.opacity = time == nil ? 0.8 : 0.35 + 0.65 * lift
                context.fill(Path(ellipseIn: CGRect(x: 1 + 7 * Double(i), y: 5 - 3 * lift,
                                                    width: 4, height: 4)), with: .foreground)
            }
        }
    }
}

struct PhoneLoading: View {
    let title: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 16) {
            Sketch(ink: Ink(dark: scheme == .dark), waiting: true)
            Text(title).foregroundStyle(.secondary)
        }
    }
}

struct Sketch: View {
    let ink: Ink
    let waiting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive

    var body: some View {
        Group {
            if waiting && motionActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                    illustration(at: tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4))
                }
            } else {
                illustration(at: nil)
            }
        }.frame(width: 118, height: 68).accessibilityHidden(true)
    }

    private func illustration(at time: Double?) -> some View {
        Canvas { ctx, _ in
            func shape(_ points: [CGFloat], _ fill: Color? = nil, _ weight: CGFloat = 1.8) {
                var path = Path()
                for i in stride(from: 0, to: points.count, by: 2) {
                    let p = CGPoint(x: points[i], y: points[i + 1])
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                if let fill { path.closeSubpath(); ctx.fill(path, with: .color(fill)) }
                ctx.stroke(path, with: .color(ink.text), style: .init(lineWidth: weight, lineCap: .round, lineJoin: .round))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 4,y: 57,width: 100,height: 9)), with:.color(ink.line))
            shape([11,50,13,12,16,10,74,6,76,9,74,48,16,53],ink.text)
            shape([14,49,16,14,18,13,73,9,72,46],ink.paper)
            shape([13,50,72,47,84,54,81,57,31,62,4,57,4,55],ink.paper)
            shape([4,56,30,59,83,54],nil,1.4)
            shape([24,53,68,50],nil,1.5)
            shape([34,55,56,53.5],nil,1.5)
            // A click on the Mac, then a short response from the phone.
            func pulse(_ centre: Double, _ radius: Double) -> Double {
                guard let time else { return 0 }
                let distance = min(1, abs(time - centre) / radius)
                return (1 + cos(.pi * distance)) / 2
            }
            let base = ctx
            let tap = pulse(0.47, 0.30)
            ctx.translateBy(x: -4 * tap, y: -3 * tap)
            shape([37,23,37,40,42,36,46,43,50,41,46,34,53,34],ink.text,1.2)
            if time != nil { ctx.opacity = 0.24 + 0.76 * pulse(0.51, 0.29) }
            shape([30,24,26,23]); shape([33,19,31,15]); shape([43,19,46,16])
            ctx = base
            ctx.translateBy(x: 0, y: -4 * pulse(1.03, 0.36))
            shape([68,58,75,16,79,14,104,17,106,20,99,62,96,65,71,62],ink.text)
            shape([71,58,78,18,80,16,103,19,104,21,97,61,95,63,73,60],ink.paper,1.5)
            shape([88,20,94,21]); shape([81,57.5,88,58.5]); shape([75,37,100,40],nil,1.3)
            shape([85,31,91,25]); shape([90,32,94,28])
            // The response travels with the handset as it lifts.
            let screen = pulse(1.16, 0.48)
            if time != nil { ctx.opacity = screen }
            shape([82,46,94,47],nil,1.4)
            shape([82,50,89,50.5],nil,1.4)
            ctx = base
            if time != nil { ctx.opacity = 0.22 + 0.78 * pulse(1.15, 0.42) }
            shape([96,7,96,1]); shape([103,10,108,4]); shape([109,16,115,14])
            ctx = base
            // The signal crosses the gap in both directions, with a short rest between trips.
            if let time {
                for (start, reverse) in [(0.64, false), (1.34, true)] {
                    let travel = (time - start) / 0.34
                    if (0...1).contains(travel) {
                        let x = reverse ? 75 - 22 * travel : 53 + 22 * travel
                        ctx.opacity = sin(.pi * travel)
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: 27 - 3 * sin(.pi * travel),
                                                       width: 3.5, height: 3.5)), with: .color(ink.text))
                    }
                }
            }
            ctx = base
            // A quiet acknowledgement on the Mac closes the exchange before the loop rests.
            if time != nil { ctx.opacity = 0.18 + 0.82 * pulse(1.70, 0.30) }
            shape([6,31,1,29]); shape([5,24,2,19])
        }
    }
}

private struct SidebarPreferences: View {
    @ObservedObject var model: DesktopModel
    let namespace: Namespace.ID
    @Bindable private var settings = InterfaceSettings.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = Ink(dark: scheme == .dark)
        let language = settings.effectiveLanguage
        let theme: InterfaceTheme = scheme == .dark ? .dark : .light
        VStack(spacing: 2) {
            if model.developerMode {
                Button(action: model.exitDeveloperMode) {
                    row("hammer", ui("退出开发者模式", "Exit developer mode"))
                }.buttonStyle(HoverRow())
            }
            Button { model.showingHelp = true } label: {
                row("questionmark.circle", ui("帮助", "Help"))
                    .foregroundStyle(model.showingHelp ? ink.text : ink.muted)
            }
            .buttonStyle(HoverRow())
            .background { SidebarHighlight(namespace: namespace, selected: model.showingHelp) }
            .accessibilityAddTraits(model.showingHelp ? .isSelected : [])
            ink.line.frame(height: 1).padding(.horizontal, 10).padding(.vertical, 5)
            HStack(spacing: 4) {
                MenuTrigger(title: ui("语言", "Language"), width: 166) {
                    InterfaceLanguage.allCases.map { option in
                        MenuChoice(title: option.title, selected: settings.language == option) {
                            settings.language = option
                        }
                    }
                } label: {
                    preferenceLabel("globe", language.title)
                }
                .accessibilityValue(language.title)
                MenuTrigger(title: ui("主题", "Theme"), width: 188) {
                    InterfaceTheme.allCases.map { option in
                        MenuChoice(title: option.title, icon: option.icon, selected: settings.theme == option) {
                            settings.theme = option
                        }
                    }
                } label: {
                    preferenceLabel(theme.icon, theme.title)
                        .contentTransition(.opacity)
                }
                .accessibilityValue(theme.title)
            }
        }
        .buttonStyle(HoverRow())
        .foregroundStyle(ink.muted)
    }

    private func preferenceLabel(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title).lineLimit(1).minimumScaleFactor(0.9)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
        }
        .font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
    }

    private func row(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).frame(width: 19)
            Text(title).lineLimit(1).minimumScaleFactor(0.9)
            Spacer(minLength: 0)
        }
        .font(.system(size: 13)).padding(.horizontal, 12).frame(height: 32).contentShape(Rectangle())
    }
}

struct WorkspaceBrand: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var greeting = false
    @State private var peek = false
    @Environment(\.workspaceMotionActive) private var motionActive
    private static let dark = ScreenMoorMark.image(pixels: 68, surface: .darkSidebar)
    private static let light = ScreenMoorMark.image(pixels: 68, surface: .lightSidebar)

    var body: some View {
        HStack(spacing: 9) {
            KeyframeAnimator(initialValue: CGFloat.zero, trigger: greeting) { progress in
                let resting = scheme == .dark ? Self.dark : Self.light
                let mark = progress == 0 || reduceMotion ? resting : ScreenMoorMark.image(
                    pixels: 68, surface: scheme == .dark ? .darkSidebar : .lightSidebar, greeting: progress)
                Image(decorative: mark, scale: 2)
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
                    .contentTransition(.opacity)
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: 0.72)
                MoveKeyframe(0)
            }
            .background(alignment: .bottom) {
                if motionActive && !reduceMotion {
                    KeyframeAnimator(initialValue: 0.0, trigger: peek) { phase in
                        Canvas { context, size in
                            CatScene.peek.draw(in: &context, size: size, phase: phase, ink: Ink(dark: scheme == .dark))
                        }
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: CatScene.peek.duration)
                        MoveKeyframe(0)
                    }
                    .frame(width: 76, height: 44).offset(y: -23)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            Text("ScreenMoor").font(.system(size: 17, weight: .semibold))
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside && motionActive && !reduceMotion { greeting.toggle() }
        }
        .onTapGesture(count: 3) { if motionActive && !reduceMotion { peek.toggle() } }
    }
}

struct PhotoSyncRow: View {
    @State private var setup = false
    @ObservedObject var model: DesktopModel
    let ink: Ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive

    @ViewBuilder private var syncIcon: some View {
        if model.status.syncing {
            let icon = Image(systemName: "arrow.triangle.2.circlepath")
            if motionActive && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { tick in
                    let t = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6)
                    icon.rotationEffect(.degrees(360 * t / 1.6))
                }
            } else {
                icon
            }
        } else {
            Image(systemName: "photo.on.rectangle")
        }
    }

    var body: some View {
        let phone = model.status
        let added = phone.newPhotoCount
        let animate = motionActive && !reduceMotion && added > 0
        HStack(spacing: 12) {
            syncIcon.foregroundStyle(ink.muted).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(ui("Apple 照片 · 全部相册", "Apple Photos · All albums")).fontWeight(.medium)
                    if !phone.syncing && !phone.checked.isEmpty {
                        Text(phone.checked).font(.caption).foregroundStyle(ink.muted)
                    }
                }
                Text(phone.syncing ? model.syncProgress : phone.syncSummary)
                    .font(.callout).foregroundStyle(ink.muted).lineLimit(2).truncationMode(.tail)
                    .monospacedDigit()
                    .contentTransition(animate ? .numericText(value: Double(added)) : .identity)
                    .animation(animate ? .easeOut(duration: 0.24) : nil, value: added)
                    .help(phone.galleryImportHint)
            }
            Spacer(minLength: 0)
            Button { setup = true } label: {
                Label(ui("Apple 照片设置", "Apple Photos Settings"), systemImage: "gearshape")
                    .labelStyle(.iconOnly).frame(width: 28, height: 28)
            }.buttonStyle(HoverRow()).help(ui("设置系统照片图库路径和权限", "Set library path and Photos access"))
                .sheet(isPresented: $setup) { PhotoSetup(model: model) }
            Button(phone.syncTitle, action: model.syncPhotos)
                .buttonStyle(WorkspaceAction()).fixedSize()
                .help(ui("同步所有相册中的新增原件，与所选项目无关  ⇧⌘R",
                         "Sync new originals from every album, regardless of selection  ⇧⌘R"))
        }
    }
}

struct WorkspaceView: View {
    @State private var detailsExpanded = false
    @State private var pinTarget = false
    @Namespace private var selection
    private var refreshID: UUID { model.refreshID }
    @State private var loadingBrowser: Page?
    @ObservedObject var model: DesktopModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    private var motionActive: Bool { model.workspaceVisible && appearsActive }
    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var phone: PhoneStatus { model.status }
    private func refreshHint(_ item: Page) -> String? {
        switch item {
        case .overview: phone.supported ? ui("刷新设备信息", "Refresh device details") : nil
        case .gallery: phone.galleryRefreshHint
        case .files: ui("刷新手机文件", "Refresh phone files")
        case .mirror: nil
        }
    }
    private var waitingForUSB: Bool { !phone.online && !model.failed && !phone.multiple }
    private var hasCableOnly: Bool { !phone.online && !phone.multiple && model.usbFileMode.withoutDebug }
    private var inspectionFailed: Bool { !phone.online && model.usbFileMode == .inspectionFailed }

    private var connection: String {
        if phone.multiple { return ui("请只连接一台手机", "Connect only one phone") }
        if hasCableOnly { return ui("USB 已连接，调试接口未就绪", "USB connected, debugging unavailable") }
        if inspectionFailed { return ui("无法读取 USB 状态", "USB status unavailable") }
        if model.failed { return ui("连接服务不可用", "Connection service unavailable") }
        if model.detecting { return ui("等待 USB 调试授权", "Waiting for USB debugging permission") }
        return phone.online ? ui("USB 已连接", "USB connected") : ui("USB 未连接", "USB disconnected")
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebar {
                sidebar.frame(width: 214).padding(.trailing, 1).background(ink.side)
                    .overlay(alignment: .trailing) { ink.line.frame(width: 1) }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                Group {
                    if model.showingHelp {
                        AppHelp(origin: model.page)
                    } else {
                        switch model.page {
                        case .overview: overview
                        case .mirror: mirrorPage
                        case .gallery: GalleryPage(model: model, refreshID: refreshID)
                        case .files: FilesPage(model: model, refreshID: refreshID)
                        }
                    }
                }.id(model.showingHelp ? nil : model.cacheID).frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.collapsedSidebar, model.sidebar ? nil : $model.sidebar)
                .environment(\.toolbarLoading, !model.showingHelp && (loadingBrowser != nil || (model.page == .overview && model.updatingOverview)))
                .onPreferenceChange(LoadingBrowser.self) { loadingBrowser = $0 }
                if let plan = model.resumable, !model.hasActiveWork {
                    ResumeShelf(model: model, plan: plan, ink: ink)
                } else if let point = model.pausedCheckpoint {
                    HStack(spacing: 12) {
                        ResourceGaugeFill(fraction: point.fraction, tint: ink.muted, track: ink.line)
                            .frame(minWidth: 56, maxWidth: 155).frame(height: 5).accessibilityHidden(true)
                        Label(ui("传输已暂停，等待重新连接", "Transfer paused until reconnection"), systemImage: "pause.circle")
                        Spacer()
                    }
                    .font(.callout).foregroundStyle(ink.muted)
                    .padding(.horizontal, 24).padding(.vertical, 10).background(ink.side)
                }
                if let batch = model.batch {
                    TransferShelf(model: model, batch: batch, ink: ink).id(ObjectIdentifier(batch))
                }
                if !model.notice.isEmpty || model.undoCount > 0 || (model.transferring && model.batch == nil) {
                    HStack {
                        if model.transferring { ActivityDots() }
                        else if let outcome = model.transferOutcome, !model.notice.isEmpty {
                            Image(systemName: outcome == .complete ? "checkmark.circle.fill" :
                                  outcome == .partial ? "exclamationmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(outcome == .complete ? ink.green : ink.muted)
                                .transition(.scale(scale: 0.65).combined(with: .opacity))
                                .accessibilityHidden(true)
                        }
                        Text(!model.notice.isEmpty ? model.notice : (model.undoCount > 0
                             ? ui("已更新手机文件", "Phone files updated") : ui("正在传输", "Transferring")))
                            .font(.callout).foregroundStyle(ink.muted).lineLimit(2)
                        Spacer()
                        if !model.transferring {
                            if model.undoCount > 0 {
                                Button(ui("撤销", "Undo")) { Task { await model.undoLastFileEdit() } }
                                    .help(ui("撤销上次移动或重命名（⌘Z）", "Undo last move or rename (⌘Z)"))
                                    .disabled(model.hasActiveWork)
                            }
                            Button { model.notice = ""; model.clearUndo() } label: {
                                Label(ui("关闭", "Dismiss"), systemImage: "xmark").labelStyle(.iconOnly)
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 26).padding(.vertical, 11).background(ink.side)
                        .animation(reduceMotion || !motionActive
                                   ? nil : .easeOut(duration: 0.28),
                                   value: model.transferring ? nil : model.transferOutcome)
                }
                if let activity = model.backgroundActivity,
                   !model.status.syncing || model.preparingPhotos != nil || model.showingHelp ||
                   (model.page != .gallery && model.page != .overview) {
                    HStack {
                        ActivityDots()
                        Text(activity).monospacedDigit().lineLimit(2)
                        Spacer()
                    }
                    .font(.callout).foregroundStyle(ink.muted)
                    .padding(.horizontal, 26).padding(.vertical, 11).background(ink.side)
                }
            }
        }
        .onChange(of: model.cacheID) { detailsExpanded = false }
        .animation(motionActive && !reduceMotion ? .smooth(duration: 0.24) : nil, value: model.sidebar)
        .menuLayer()
        .environment(\.workspaceMotionActive, motionActive)
        .environment(\.locale, Locale(identifier: InterfaceSettings.shared.effectiveLanguage.rawValue))
        .background(ink.paper).foregroundStyle(ink.text)
        .animation(motionActive && !reduceMotion ? .easeInOut(duration: 0.25) : nil, value: scheme)
        .ignoresSafeArea()
    }

    private var favorites: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ui("常用文件夹", "Favorites")).font(.caption.weight(.medium)).foregroundStyle(ink.muted)
            if pinTarget {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(ink.blue).frame(maxWidth: .infinity).frame(height: 25)
                    .background(ink.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(ink.blue, style: StrokeStyle(dash: [4, 3])) }
                    .transition(.scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
                    .accessibilityHidden(true)
            }
            if model.favorites.isEmpty && !pinTarget {
                Text(ui("拖入手机文件夹收藏", "Drag a phone folder here")).font(.caption).foregroundStyle(ink.muted)
            } else if !model.favorites.isEmpty {
                ScrollViewReader { reader in
                    ScrollView {
                        FavoriteFolders(model: model, ink: ink).id(model.cacheID)
                    }.frame(height: CGFloat(min(pinTarget ? 2 : 3, model.favorites.count)) * 27)
                    .onChange(of: model.favorites.first) { _, folder in
                        if let folder { reader.scrollTo(folder, anchor: .top) }
                    }
                }
            }
        }.padding(.horizontal, 10).padding(.vertical, 9)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Spacer()
                if phone.online && (model.batch != nil || !model.transfers.history.isEmpty || !model.transfers.waiting.isEmpty) {
                    TransferListButton(model: model, ink: ink)
                }
                SidebarToggle(visible: $model.sidebar)
            }.frame(height: 46).padding(.trailing, 6)
            WorkspaceBrand().padding(.leading, 6).padding(.top, 8).padding(.bottom, 18)
            ForEach(Page.allCases, id: \.self) { item in
                SidebarItem(item: item, namespace: selection, selected: !model.showingHelp && model.page == item, available: item == .overview || phone.online,
                            loading: item == .overview ? model.updatingOverview : loadingBrowser == item,
                            hint: refreshHint(item)) {
                    model.selectPage(item)
                } refresh: {
                    guard loadingBrowser != item, phone.online else { return }
                    model.refresh(item)
                }
            }
            if phone.online && (model.page == .files || !model.favorites.isEmpty || pinTarget) {
                favorites
            }
            Spacer(minLength: 8)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    SidebarCat(model: model, ink: ink).padding(.bottom, 6)
                }
            SidebarPreferences(model: model, namespace: selection).padding(.bottom, 14)
        }.padding(.horizontal, 11)
        .animation(motionActive && !reduceMotion ? .smooth(duration: 0.18) : nil, value: pinTarget)
        .animation(motionActive && !reduceMotion && phone.online ? .spring(duration: 0.29, bounce: 0.24) : nil,
                   value: model.favorites)
        .onDrop(of: [FolderPromiseProvider.pin.rawValue], isTargeted: $pinTarget) { _ in
            guard let drag = BrowserTable.activeDrag, drag.session == model.cacheID, phone.online,
                  drag.files.allSatisfy(\.directory) else { return false }
            for file in drag.files.reversed() {
                model.pin(drag.folder.isEmpty ? file.name : drag.folder + "/" + file.name, session: drag.session)
            }
            return true
        }
        .animation(motionActive && !reduceMotion ? .smooth(duration: 0.22) : nil,
                   value: model.showingHelp ? nil : model.page)
    }

    private func devicePage<Actions: View, Content: View>(
        @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                VStack(alignment: .leading, spacing: 5) {
                    Text(phone.name)
                        .font(.system(size: 24, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                        .textSelection(.enabled).help(phone.name)
                    if phone.online {
                        HStack(spacing: 6) {
                            Circle().fill(ink.green).frame(width: 7, height: 7)
                            Text(connection)
                        }.font(.callout).foregroundStyle(ink.muted)
                    }
                }
                Spacer(minLength: 0)
                actions()
            }
            if model.page == .overview && !phone.online {
                connectionGuide.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22, content: content)
                        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 24)
                }
            }
        }
    }

    private var overview: some View {
        devicePage {
            if phone.online { mirrorActions }
        } content: {
            if phone.online {
                if let hint = mirrorNotice {
                    Label(hint, systemImage: Page.mirror.symbol)
                        .foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                if model.needsFileTransferGuide {
                    Label(ui("请在手机的 USB 连接方式中选择「传输文件」。若无法更改，请拔线重连。",
                             "Select File transfer on your phone. Reconnect the cable if necessary."),
                          systemImage: "cable.connector").foregroundStyle(ink.blue)
                }
                if phone.supported {
                    PhotoSyncRow(model: model, ink: ink)
                        .padding(.horizontal, 16).padding(.vertical, 14)
                        .background(ink.side, in: RoundedRectangle(cornerRadius: 12))
                }
                if model.waitingForOverview {
                    PhoneLoading(title: ui("正在读取设备信息", "Loading device details"))
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
                if let metrics = model.metrics, metrics.hasResources { resources(metrics) }
                if phone.details != nil || model.metrics?.hasDisplay == true || model.metrics?.diagnostics != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Divider()
                        Button { detailsExpanded.toggle() } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .rotationEffect(.degrees(detailsExpanded ? 90 : 0))
                                Text(ui("设备与系统信息", "Device and system details")).fontWeight(.medium)
                                Spacer()
                                if !detailsExpanded, let details = phone.details {
                                    Text([details.system, model.metrics?.systemVersion ?? details.osVersion]
                                        .filter { !$0.isEmpty }.joined(separator: " "))
                                        .foregroundStyle(ink.muted).lineLimit(1).truncationMode(.middle)
                                }
                            }.padding(.horizontal, 10).frame(height: 38).contentShape(Rectangle())
                        }.buttonStyle(HoverRow())
                            .accessibilityValue(detailsExpanded ? ui("已展开", "Expanded") : ui("已收起", "Collapsed"))
                        if detailsExpanded { deviceDetails }
                    }
                    .animation(motionActive && !reduceMotion ? .easeInOut(duration: 0.18) : nil, value: detailsExpanded)
                }
            }
        }
        .onChange(of: model.developerMode) { model.refreshID = UUID() }
        .task(id: model.workspaceVisible && phone.online && phone.supported ? refreshID : nil) {
            while model.workspaceVisible && phone.online && phone.supported && model.page == .overview && !Task.isCancelled {
                await model.refreshMetrics()
                try? await Task.sleep(for: .seconds(model.waitingForOverview || model.refreshingMetrics ? 1 : 30))
            }
        }
    }

    @ViewBuilder private var deviceDetails: some View {
        HStack(alignment: .top, spacing: 20) {
            if let details = phone.details { hardware(details) }
            if let metrics = model.metrics { display(metrics) }
        }
        if let details = phone.details {
            section(ui("系统信息", "System information")) {
                status("square.stack.3d.up", ui("操作系统", "System"), details.system)
                let version = model.metrics?.systemVersion ?? details.osVersion
                if !version.isEmpty { versionRow(version) }
                if model.developerMode {
                    if !details.osVersion.isEmpty && details.osVersion != version {
                        status("hammer", ui("构建版本", "Build"), details.osVersion)
                    }
                    if let extra = model.metrics?.diagnostics {
                        if let patch = extra.securityPatch { status("checkmark.shield", ui("安全补丁", "Security patch"), patch) }
                        if let kernel = extra.kernel { status("gearshape.2", ui("系统内核", "Kernel"), kernel) }
                        if let api = extra.apiVersion { status("chevron.left.forwardslash.chevron.right", ui("API 版本", "API level"), String(api)) }
                        if let hdc = extra.hdcVersion { status("cable.connector", ui("HDC 版本", "HDC version"), hdc) }
                        if let system = extra.performance?.system { status("square.stack.3d.down.right", ui("底层系统", "System base"), system) }
                        if let version = extra.performance?.version { status("gauge.with.dots.needle.50percent", "SmartPerf", version) }
                    }
                }
            }
        }
        if model.developerMode, let extra = model.metrics?.diagnostics { diagnostics(extra) }
    }

    @ViewBuilder private func hardware(_ details: PhoneStatus.Details) -> some View {
        let showModel = !details.modelNumber.isEmpty && details.modelNumber != phone.model
        let profile = model.metrics?.hardware
        if !details.brand.isEmpty || showModel || profile?.chip != nil || profile?.peak != nil || model.metrics?.uptime != nil {
            section(ui("基本信息", "Device details")) {
                if !details.brand.isEmpty { status("tag", ui("品牌", "Brand"), details.brand) }
                if showModel { status("smartphone", ui("设备型号", "Model"), details.modelNumber) }
                if let chip = profile?.chip { status("cpu", ui("芯片型号", "Chip"), chip.replacing("Kirin ", with: ui("麒麟 ", "Kirin "))) }
                if let peak = profile?.peak { status("speedometer", ui("最高主频", "Peak CPU clock"), peak) }
                if let uptime = model.metrics?.uptime { status("clock", ui("开机时长", "Uptime"), uptime) }
            }
        }
    }

    @ViewBuilder private func versionRow(_ version: String) -> some View {
        if model.developerMode {
            status("number", ui("系统版本", "OS version"), version)
        } else {
            Button { model.tapSystemVersion() } label: {
                HStack(spacing: 7) {
                    rowTitle("number", ui("系统版本", "OS version")).frame(width: 126, alignment: .leading)
                    Text(version).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if model.versionTaps >= 3 {
                        Text(ui("再点 \(DesktopModel.tapsRequired - model.versionTaps) 次开启开发者模式", "\(DesktopModel.tapsRequired - model.versionTaps) more clicks to enable developer mode"))
                            .font(.callout).foregroundStyle(ink.muted)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 42)
            }
            .buttonStyle(HoverRow())
            .accessibilityHint(ui("连续点按七次开启 ScreenMoor 开发者模式", "Click seven times to enable ScreenMoor developer mode"))
            .task(id: model.versionTaps) {
                guard model.versionTaps > 0 else { return }
                try? await Task.sleep(for: .seconds(DesktopModel.tapTimeout))
                if !Task.isCancelled { model.clearVersionTaps() }
            }
        }
    }

    @ViewBuilder private func diagnostics(_ extra: DeviceMetrics.Diagnostics) -> some View {
        HStack(alignment: .top, spacing: 20) {
            if extra.hardware != nil || extra.architecture != nil || extra.processors != nil || extra.abi != nil || extra.performance?.board != nil {
                section(ui("硬件与处理器", "Hardware and processor")) {
                    if let hardware = extra.hardware { status("wrench.and.screwdriver", ui("硬件版本", "Hardware"), hardware) }
                    if let board = extra.performance?.board { status("memorychip", ui("主板代号", "Board"), board) }
                    if let arch = extra.architecture { status("cpu", ui("处理器架构", "Architecture"), arch) }
                    if let cores = extra.processors { status("cpu", ui("进程可用核", "Available CPUs"), String(cores)) }
                    if let abi = extra.abi { status("app", ui("应用 ABI", "App ABI"), abi) }
                }
            }
            if extra.batteryHealth != nil || extra.technology != nil || extra.microvolts != nil {
                section(ui("电池诊断", "Battery diagnostics")) {
                    if let health = extra.batteryHealth { status("heart", ui("当前状态", "Status"), health) }
                    if let type = extra.technology { status("battery.100", ui("电池类型", "Battery type"), type) }
                    if let voltage = extra.microvolts {
                        status("bolt", ui("电池电压", "Voltage"), String(format: "%.3f V", Double(voltage) / 1_000_000))
                    }
                }
            }
        }
        if let performance = extra.performance { frequencies(performance) }
        HStack(alignment: .top, spacing: 20) {
            if (extra.virtualWidth != nil && extra.virtualHeight != nil) ||
                (extra.physicalWidth != nil && extra.physicalHeight != nil) {
                section(ui("显示参数", "Display details")) {
                    if let w = extra.virtualWidth, let h = extra.virtualHeight {
                        status("rectangle.inset.filled", ui("逻辑分辨率", "Logical size"), "\(w) × \(h) vp")
                    }
                    if let w = extra.physicalWidth, let h = extra.physicalHeight {
                        status("ruler", ui("面板尺寸", "Panel size"), "\(w) × \(h) mm")
                    }
                }
            }
            if let total = extra.swapTotalKiB, let free = extra.swapFreeKiB {
                section(ui("交换空间", "Swap")) {
                    status("memorychip", ui("可用空间", "Available"), DeviceMetrics.capacity(free))
                    status("internaldrive", ui("总容量", "Total"), DeviceMetrics.capacity(total))
                }
            }
        }
    }

    @ViewBuilder private func frequencies(_ performance: DeviceMetrics.Performance) -> some View {
        if !performance.clusters.isEmpty || performance.gpuMinHz != nil {
            section(ui("处理器频率范围", "Processor frequency ranges")) {
                HStack {
                    Text(ui("调频策略", "Policy")).frame(width: 110, alignment: .leading)
                    Text(ui("逻辑 CPU 编号", "Logical CPU IDs")).frame(maxWidth: .infinity, alignment: .leading)
                    Text(ui("最低频率", "Minimum")).frame(width: 112, alignment: .trailing)
                    Text(ui("最高频率", "Maximum")).frame(width: 112, alignment: .trailing)
                }
                .font(.callout).foregroundStyle(ink.muted).padding(.horizontal, 10).frame(height: 32)
                ForEach(performance.clusters.indices, id: \.self) { index in
                    let cluster = performance.clusters[index]
                    frequencyRow(cluster.policy ?? "CPU \(index + 1)", cluster.cpuList, cluster.minKHz, cluster.maxKHz, 1_000)
                }
                if let low = performance.gpuMinHz, let high = performance.gpuMaxHz {
                    frequencyRow("GPU", "", low, high, 1_000_000)
                }
            }
        }
    }

    private func frequencyRow(_ name: String, _ ids: String, _ low: Int, _ high: Int, _ divisor: Int) -> some View {
        HStack {
            Text(name).frame(width: 110, alignment: .leading)
            Text(ids).frame(maxWidth: .infinity, alignment: .leading)
            Text(DeviceMetrics.Performance.mhz(low, divisor: divisor)).frame(width: 112, alignment: .trailing)
            Text(DeviceMetrics.Performance.mhz(high, divisor: divisor)).frame(width: 112, alignment: .trailing)
        }
        .monospacedDigit().textSelection(.enabled).padding(.horizontal, 10).frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func display(_ metrics: DeviceMetrics) -> some View {
        if metrics.hasDisplay {
            section(ui("屏幕信息", "Display")) {
                if let w = metrics.width, let h = metrics.height {
                    status("rectangle", ui("当前分辨率", "Resolution"), "\(w) × \(h)")
                }
                if let rate = metrics.refreshRate {
                    status("metronome", ui("当前刷新率", "Refresh rate"), "\(rate) Hz")
                }
                if let fold = metrics.foldDescription {
                    status("rectangle.split.2x1", ui("折叠状态", "Fold state"), fold)
                }
                if metrics.foldDescription != nil, metrics.foldStatus != "FOLD", let folded = model.foldedResolution {
                    status("rectangle", ui("折叠时分辨率", "Folded resolution"), folded)
                }
            }
        }
    }

    private func resources(_ metrics: DeviceMetrics) -> some View {
        HStack(alignment: .top, spacing: 28) {
            if let level = metrics.batteryPercent {
                let icon = "battery.\((level + 12) / 25 * 25)percent"
                gauge(icon, ui("电池电量", "Battery"), "\(level)%", detail: metrics.batteryDetail,
                      fraction: Double(level) / 100, tint: level < 20 ? .orange : ink.green)
            }
            if let used = metrics.storageUsedKiB, let total = metrics.storageTotalKiB, total > 0 {
                gauge("internaldrive", ui("已用存储", "Storage used"), DeviceMetrics.capacity(used),
                      detail: ui("共 \(DeviceMetrics.capacity(total))", "of \(DeviceMetrics.capacity(total))"),
                      fraction: Double(used) / Double(total), tint: ink.blue)
                    .help(ui("按手机数据分区统计，不含系统分区。", "Data partition only. Excludes system storage."))
            }
            if let available = metrics.memoryAvailableKiB, let total = metrics.memoryTotalKiB, total > 0 {
                gauge("memorychip", ui("可用内存", "Memory available"), DeviceMetrics.capacity(available),
                      detail: ui("共 \(DeviceMetrics.capacity(total))", "\(DeviceMetrics.capacity(total)) total"), fraction: Double(available) / Double(total), tint: ink.blue)
                    .help(ui("系统报告的可用内存和内存总量。", "Available and total memory reported by the system."))
            }
        }.padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func gauge(_ icon: String, _ name: String, _ value: String, detail: String,
                       fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(name, systemImage: icon).foregroundStyle(ink.muted)
            Text(value).font(.system(size: 23, weight: .semibold)).monospacedDigit()
            ResourceGaugeFill(fraction: fraction, tint: tint, track: ink.line)
                .frame(height: 5).padding(.vertical, 3).accessibilityHidden(true)
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var canOpenMirror: Bool {
        phone.canProject && (phone.inSession || !model.transferring)
    }

    private var mirrorNotice: String? {
        if phone.mirrorBlock != nil || ["locked", "protected", "no_video", "failed"].contains(phone.mirror) {
            return phone.projection + " · " + mirrorHint
        }
        if phone.mirror == "idle", model.transferring {
            return ui("文件传输完成后可开始投屏。", "You can start mirroring once the transfer finishes.")
        }
        return phone.waiting || ["connecting", "stopping"].contains(phone.mirror) ? phone.projection : nil
    }

    private var mirrorActions: some View {
        HStack(spacing: 8) {
            if phone.inSession {
                Button(ui("结束投屏", "Stop mirroring")) { model.action("stop") }
                    .buttonStyle(WorkspaceAction()).help(ui("结束投屏  ⌘.", "Stop mirroring  ⌘."))
            }
            Button { model.action("start") } label: {
                Label(phone.inSession ? ui("查看投屏", "View mirror") : ui("开始投屏", "Start mirroring"),
                      systemImage: Page.mirror.symbol)
            }.buttonStyle(WorkspaceAction(primary: true)).disabled(!canOpenMirror)
                .help(ui("打开投屏窗口  ⌘P", "Open mirror window  ⌘P"))
        }
    }

    private var mirrorHint: String {
        switch phone.mirror {
        case "streaming": ui("在投屏窗口中，用 Mac 的键盘和鼠标操作手机。", "Use your Mac keyboard and mouse to control your phone in the mirror window.")
        case "connecting": ui("正在等待手机传回第一帧画面。", "Waiting for the first frame from your phone.")
        case "stopping": ui("断开后可以重新开始投屏。", "You can start again once mirroring stops.")
        case "locked": ui("解锁手机后，将在原窗口恢复投屏。", "Unlock your phone to resume in this window.")
        case "protected": ui("请在手机上切换到其他页面，投屏会自动恢复。", "Switch screens on your phone to resume mirroring.")
        case "failed", "no_video": ui("请回到手机桌面并检查 USB 连接，然后重新投屏。", "Go to your phone’s home screen, check the USB cable and try again.")
        default:
            switch phone.mirrorBlock {
            case "LOCKED":
                phone.waiting ? ui("解锁手机后会自动重试。", "Mirroring will retry when you unlock your phone.")
                    : ui("请解锁手机后再开始投屏。", "Unlock your phone, then start mirroring again.")
            case "PROTECTED":
                phone.waiting ? ui("请在手机上切换到其他页面，ScreenMoor 会自动重试。", "Switch screens on your phone. ScreenMoor will retry automatically.")
                    : ui("请在手机上切换到其他页面，再开始投屏。", "Switch screens on your phone, then start mirroring again.")
            case "UNKNOWN":
                phone.waiting ? ui("请回到手机桌面，ScreenMoor 会自动重试。", "Go to your phone’s home screen. ScreenMoor will retry automatically.")
                    : ui("请回到手机桌面，再开始投屏。", "Go to your phone’s home screen, then start mirroring again.")
            default:
                ui("投屏后，可以用 Mac 的键盘和鼠标操作手机。", "Start mirroring to control your phone with your Mac keyboard and mouse.")
            }
        }
    }

    private var mirrorPage: some View {
        devicePage {
            mirrorActions
        } content: {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 9) {
                        if phone.inSession {
                            Circle().fill(phone.mirror == "streaming" ? ink.green : Color.orange)
                                .frame(width: 9, height: 9)
                        }
                        Text(phone.projection).font(.system(size: 23, weight: .semibold))
                    }
                    Text(phone.mirror == "idle" && model.transferring && phone.mirrorBlock == nil
                         ? (mirrorNotice ?? mirrorHint) : mirrorHint).foregroundStyle(ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Sketch(ink: ink, waiting: waitingForUSB || phone.mirror == "connecting" ||
                       phone.mirror == "stopping" || (phone.mirror == "idle" && phone.waiting))
                    .scaleEffect(1.45)
                    .frame(width: 188, height: 116)
            }
            .padding(26)
            .background(ink.side, in: RoundedRectangle(cornerRadius: 18))

            section(ui("投屏窗口快捷键", "Mirror window shortcuts")) {
                HStack(spacing: 38) {
                    VStack(spacing: 0) {
                        shortcut("chevron.left", ui("返回上一页", "Go back"), "⌘⌫")
                        shortcut("house", ui("回到桌面", "Home screen"), "⇧⌘H")
                        shortcut("square.on.square", ui("最近任务", "Recent apps"), "⇧⌘O")
                    }
                    VStack(spacing: 0) {
                        shortcut("camera", ui("截取画面", "Screenshot"), "⇧⌘S")
                        shortcut("rotate.right", ui("旋转画面", "Rotate screen"), "⌘R")
                        shortcut("pin", ui("窗口置顶", "Keep on top"), "⌘T")
                    }
                }.padding(.horizontal, 6)
            }
            Label(ui("把指针移到投屏窗口边缘，即可显示工具栏。", "Move the pointer to the edge of the mirror window to reveal its controls."), systemImage: "cursorarrow")
                .foregroundStyle(ink.muted).padding(.leading, 6)
        }
    }

    private func shortcut(_ symbol: String, _ name: String, _ keys: String) -> some View {
        HStack {
            rowTitle(symbol, name)
            Spacer()
            Text(keys).font(.system(size: 13, weight: .medium)).tracking(2)
                .padding(.horizontal, 8).frame(height: 25)
                .background(ink.side, in: RoundedRectangle(cornerRadius: 6))
        }.frame(minHeight: 44).accessibilityElement(children: .combine)
    }

    private func section<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.muted)
                .padding(.leading, 6).frame(height: 30).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private var connectionGuide: some View {
        DisconnectedGuide(ink: ink, title: connection, hint: connectionHint,
                          unplugged: waitingForUSB && !model.detecting && !hasCableOnly && !inspectionFailed,
                          hasCableOnly: hasCableOnly, retry: model.retry)
    }

    private var connectionHint: String {
        if phone.multiple { return ui("请断开其他手机，只保留要使用的这一台。", "Disconnect the other phones and keep the one you want to use connected.") }
        if hasCableOnly {
            let reason = model.usbFileMode == .mtpOnly
                ? ui("当前只检测到文件传输（MTP）。", "Only file transfer (MTP) is available. ")
                : ui("暂未检测到手机的调试接口（HDC）。", "The phone’s debugging interface (HDC) is unavailable. ")
            return reason + ui("请解锁手机，在开发者选项中重新开启 USB 调试，并按提示允许这台 Mac。",
                                "Unlock your phone, turn USB debugging off and on in Developer options, then allow this Mac if prompted.")
        }
        if inspectionFailed { return ui("请稍后重新检测 USB 设备。", "Try checking USB devices again in a moment.") }
        if model.failed { return ui("请检查数据线，然后重新连接。", "Check the USB cable and reconnect.") }
        if model.detecting { return ui("解锁手机，允许这台 Mac 进行 USB 调试。", "Unlock your phone and allow USB debugging on this Mac.") }
        return ui("用数据线连接手机，在开发者选项中打开 USB 调试。", "Connect your phone with a USB cable and enable USB debugging in Developer options.")
    }

    private func rowTitle(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 22).foregroundStyle(ink.muted)
            Text(name).font(.system(size: 14, weight: .medium))
        }
    }

    private func status(_ symbol: String, _ name: String, _ value: String, color: Color? = nil) -> some View {
        HStack(spacing: 7) {
            rowTitle(symbol, name).frame(width: model.page == .overview ? 126 : 166, alignment: .leading)
            if let color { Circle().fill(color).frame(width: 7, height: 7) }
            Text(value).foregroundStyle(color ?? ink.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 42)
        .accessibilityElement(children: .combine)
    }
}

struct ResourceGaugeFill: View {
    let fraction: Double
    let tint: Color
    let track: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(track)
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geometry.size.width * min(1, max(0, fraction)))
                }
        }
        .animation(motionActive && !reduceMotion ? .easeInOut(duration: 0.38) : nil,
                   value: fraction)
    }
}

private struct DisconnectedGuide: View {
    let ink: Ink
    let title: String
    let hint: String
    @Environment(\.workspaceMotionActive) private var motionActive
    let unplugged: Bool
    let hasCableOnly: Bool
    let retry: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var checking = false
    @State private var checked = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if hasCableOnly {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 46, weight: .medium))
                        .foregroundStyle(ink.blue)
                } else if motionActive && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 20)) { tick in
                        connectors(at: tick.date.timeIntervalSinceReferenceDate)
                    }
                } else {
                    connectors(at: nil)
                }
            }
            .frame(width: 146, height: 76).accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .semibold)).padding(.top, 16)
            Text(checked && unplugged
                 ? ui("未检测到手机，请检查数据线和 USB 调试设置。", "No phone detected. Check the cable and USB debugging settings.")
                 : hint)
                .foregroundStyle(ink.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            Button {
                checking = true
                checked = false
                retry()
            } label: {
                Label(checking ? ui("正在检测", "Checking") :
                        (hasCableOnly ? ui("重新检测", "Check again") : ui("重新连接", "Reconnect")),
                      systemImage: "arrow.clockwise")
            }
            .buttonStyle(WorkspaceAction(primary: true)).disabled(checking).padding(.top, 22)
            .task(id: checking) {
                guard checking else { return }
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                checking = false
                checked = true
            }
        }
        .frame(maxWidth: 380).padding(.horizontal, 24)
        .contentShape(Rectangle()).onHover { hovering = $0 }
    }

    private func connectors(at time: Double?) -> some View {
        let near = hovering || checking
        let detecting = checking
        let cycle = (time ?? 0).truncatingRemainder(dividingBy: 2.4)
        func ease(_ value: Double) -> Double {
            let x = min(1, max(0, value))
            return x * x * (3 - 2 * x)
        }
        // The loose plugs approach, rest briefly, then separate. A retry draws them closer.
        let approach = ease((cycle - 0.20) / 0.62) - ease((cycle - 1.55) / 0.58)
        let distance = time == nil ? 2 : detecting ? 7 + 1.5 * sin(cycle * .pi * 2 / 0.6)
                       : near ? 7 : 2 + 3.5 * approach
        let signal = near ? 1 : time == nil ? 0.6 : 0.24 + 0.70 * approach
        let accent = near ? ink.green : ink.text
        return ZStack {
            ForEach([false, true], id: \.self) { socket in
                ZStack {
                    Path { path in
                        path.move(to: CGPoint(x: 6, y: 55))
                        path.addCurve(to: CGPoint(x: 32, y: 38),
                                      control1: CGPoint(x: 18, y: 55), control2: CGPoint(x: 11, y: 38))
                    }.stroke(ink.text, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    if !socket {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(ink.paper).stroke(ink.text, lineWidth: 2)
                            .frame(width: 17, height: 16).position(x: 54, y: 38)
                        ForEach([35, 41], id: \.self) { y in
                            Rectangle().fill(ink.text).frame(width: 4, height: 3).position(x: 57, y: CGFloat(y))
                        }
                    }
                    RoundedRectangle(cornerRadius: 5).fill(ink.text)
                        .frame(width: socket ? 33 : 23, height: 26).position(x: socket ? 46 : 39, y: 38)
                    Capsule().fill(ink.paper).frame(width: 3, height: 12).position(x: socket ? 57 : 34, y: 38)
                }
                .frame(width: 146, height: 76)
                .rotationEffect(.degrees(socket ? 180 : 0))
                .offset(x: (socket ? -1 : 1) * distance)
            }
            ForEach([0, 1, 2], id: \.self) { i in
                Capsule().fill(accent).frame(width: 2.5, height: 8)
                    .offset(y: -23).rotationEffect(.degrees(Double(i - 1) * 28))
                    .opacity(detecting && time != nil
                             ? 0.20 + 0.80 * (1 - cos((cycle / 0.6 - Double(i) / 3) * 2 * .pi)) / 2
                             : 1)
            }
            .opacity(signal)
        }
        .rotationEffect(.degrees(-8))
        .animation(time == nil ? nil : .easeInOut(duration: 0.24), value: near)
    }
}
