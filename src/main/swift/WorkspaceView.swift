import SwiftUI
import AppKit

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

struct WorkspaceToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10, content: content)
            .frame(minHeight: 34)
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 12)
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

private struct SidebarItem: View {
    let item: Page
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
                    Text(item.rawValue)
                    Spacer()
                }
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? ink.text : ink.text.opacity(0.75))
                .frame(height: 36).padding(.horizontal, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityActions {
                if available && hint != nil && !loading { Button("刷新", action: refresh) }
            }
            if let hint, available && hovering {
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(ink.muted)
                        .frame(width: 28, height: 28).opacity(loading ? 0 : 1)
                        .overlay { if loading { ProgressView().controlSize(.small) } }
                }
                .buttonStyle(HoverRow()).disabled(loading)
                .help(hint).accessibilityLabel("刷新" + item.rawValue).accessibilityHint(hint)
                .padding(.trailing, 5)
            }
        }
        .background(ink.text.opacity(hovering && available ? 0.085 : selected ? 0.063 : 0),
                    in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .disabled(!available)
        .opacity(available ? 1 : 0.52)
    }
}

// Original workspace illustration, drawn in points to stay sharp at either backing scale.
private struct Sketch: View {
    let ink: Ink
    var body: some View {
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
            shape([37,23,37,40,42,36,46,43,50,41,46,34,53,34],ink.text,1.2)
            shape([30,24,26,23]); shape([33,19,31,15]); shape([43,19,46,16])
            shape([68,58,75,16,79,14,104,17,106,20,99,62,96,65,71,62],ink.text)
            shape([71,58,78,18,80,16,103,19,104,21,97,61,95,63,73,60],ink.paper,1.5)
            shape([88,20,94,21]); shape([81,57.5,88,58.5]); shape([75,37,100,40],nil,1.3)
            shape([85,31,91,25]); shape([90,32,94,28])
            shape([96,7,96,1]); shape([103,10,108,4]); shape([109,16,115,14])
            shape([6,31,1,29]); shape([5,24,2,19])
        }.frame(width: 118, height: 68).accessibilityHidden(true)
    }
}

struct WorkspaceBrand: View {
    @Environment(\.colorScheme) private var scheme
    private static let dark = ScreenMoorMark.image(pixels: 68, surface: .darkSidebar)
    private static let light = ScreenMoorMark.image(pixels: 68, surface: .lightSidebar)

    var body: some View {
        HStack(spacing: 9) {
            Image(decorative: scheme == .dark ? Self.dark : Self.light, scale: 2)
                .interpolation(.high)
                .frame(width: 34, height: 34)
            Text("ScreenMoor").font(.system(size: 17, weight: .semibold))
        }
    }
}

struct WorkspaceView: View {
    @State private var refreshID = UUID()
    @State private var loadingBrowser: Page?
    @ObservedObject var model: DesktopModel
    @Environment(\.colorScheme) private var scheme
    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var phone: PhoneStatus { model.status }
    private func refreshHint(_ item: Page) -> String? {
        switch item {
        case .overview: phone.supported ? "刷新设备信息" : nil
        case .gallery: phone.galleryRefreshHint
        case .files: "刷新手机文件"
        case .mirror: nil
        }
    }
    private var connection: String {
        if phone.multiple { return "请只连接一台手机" }
        if model.failed { return "连接服务不可用" }
        if model.detecting { return "等待 USB 调试授权" }
        return phone.online ? "USB 已连接" : "USB 未连接"
    }

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebar {
                sidebar.frame(width: 214).background(ink.side)
                ink.line.frame(width: 1)
            }
            VStack(spacing: 0) {
                titleBar
                Group {
                    switch model.page {
                    case .overview: overview
                    case .mirror: mirrorPage
                    case .gallery: GalleryPage(model: model, refreshID: refreshID)
                    case .files: FilesPage(model: model, refreshID: refreshID)
                    }
                }.id(model.cacheID).frame(maxWidth: .infinity, maxHeight: .infinity)
                .onPreferenceChange(LoadingBrowser.self) { loadingBrowser = $0 }
                if !model.notice.isEmpty {
                    HStack {
                        if model.transferring { ProgressView().controlSize(.small) }
                        Text(model.notice).font(.callout).foregroundStyle(ink.muted)
                        Spacer()
                        if !model.transferring {
                            Button { model.notice = "" } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 26).padding(.vertical, 11).background(ink.side)
                }
            }
        }
        .background(ink.paper).foregroundStyle(ink.text)
        .disabled(model.transferring)
        .ignoresSafeArea()
    }

    private var toggle: some View {
        Button { model.sidebar.toggle() } label: {
            Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
                .foregroundStyle(ink.muted).frame(width: 30, height: 28)
        }.buttonStyle(HoverRow()).help("切换侧栏  ⌃⌘S").accessibilityLabel("切换侧栏")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Spacer(); toggle }.frame(height: 46).padding(.trailing, 6)
            WorkspaceBrand().padding(.leading, 6).padding(.top, 12).padding(.bottom, 23)
            Text("工作区").font(.system(size: 12, weight: .medium)).foregroundStyle(ink.muted)
                .padding(.leading, 12).padding(.bottom, 6)
            ForEach(Page.allCases, id: \.self) { item in
                SidebarItem(item: item, selected: model.page == item, available: item == .overview || phone.online,
                            loading: item == .overview ? model.refreshingMetrics : loadingBrowser == item,
                            hint: refreshHint(item)) {
                    model.page = item
                    model.notice = ""
                } refresh: {
                    guard loadingBrowser != item, phone.online, !model.transferring else { return }
                    if item == .files { model.folderIndex.clear() }
                    if item == .gallery {
                        model.galleryIndex.clear()
                        model.action("discard-gallery-index")
                    }
                    if item == .gallery && phone.supported && !phone.syncing { model.action("sync-if-idle") }
                    if model.page == item { refreshID = UUID() }
                    else { model.page = item }
                }
            }
            Spacer()
        }.padding(.horizontal, 11)
    }

    private var titleBar: some View {
        HStack {
            if !model.sidebar { toggle.padding(.leading, 92) }
            Spacer()
        }
        .frame(height: 46)
    }

    private func devicePage<Actions: View, Content: View>(
        @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                Text(phone.name)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                    .textSelection(.enabled).help(phone.name)
                Spacer(minLength: 0)
                actions()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22, content: content)
                    .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 24)
            }
        }
    }

    private var overview: some View {
        devicePage {
            if model.developerMode {
                Button("退出开发者模式", action: model.exitDeveloperMode).buttonStyle(WorkspaceAction())
            }
            if phone.online {
                HStack(spacing: 7) {
                    Circle().fill(ink.green).frame(width: 7, height: 7)
                    Text(connection).foregroundStyle(ink.green)
                }.fixedSize()
            } else if model.failed {
                Button(action: model.retry) {
                    Label("重新连接", systemImage: "arrow.clockwise")
                }.buttonStyle(WorkspaceAction(primary: true))
            }
        } content: {
            if phone.online {
                if let metrics = model.metrics, metrics.hasResources { resources(metrics) }
                if let details = phone.details {
                    HStack(alignment: .top, spacing: 20) {
                        hardware(details)
                        if let metrics = model.metrics { display(metrics, details.modelNumber) }
                    }
                    section("系统信息") {
                        status("square.stack.3d.up", "操作系统", details.system)
                        let version = model.metrics?.systemVersion ?? details.osVersion
                        if !version.isEmpty { versionRow(version) }
                        if model.developerMode {
                            if !details.osVersion.isEmpty && details.osVersion != version {
                                status("hammer", "构建版本", details.osVersion)
                            }
                            if let extra = model.metrics?.diagnostics {
                                if let patch = extra.securityPatch { status("checkmark.shield", "安全补丁", patch) }
                                if let kernel = extra.kernel { status("gearshape.2", "系统内核", kernel) }
                                if let api = extra.apiVersion { status("chevron.left.forwardslash.chevron.right", "API 版本", String(api)) }
                                if let hdc = extra.hdcVersion { status("cable.connector", "HDC 版本", hdc) }
                                if let system = extra.performance?.system { status("square.stack.3d.down.right", "底层系统", system) }
                                if let version = extra.performance?.version { status("gauge.with.dots.needle.50percent", "SmartPerf", version) }
                            }
                        }
                    }
                }
                if model.developerMode, let extra = model.metrics?.diagnostics { diagnostics(extra) }
            } else {
                connectionGuide
            }
        }
        .onChange(of: model.developerMode) { refreshID = UUID() }
        .task(id: refreshID) {
            while phone.online && phone.supported && model.page == .overview && !Task.isCancelled {
                await model.refreshMetrics()
                try? await Task.sleep(for: .seconds(model.refreshingMetrics ? 1 : 30))
            }
        }
    }

    @ViewBuilder private func hardware(_ details: PhoneStatus.Details) -> some View {
        let showModel = !details.modelNumber.isEmpty && details.modelNumber != phone.model
        let profile = model.metrics?.hardware
        if !details.brand.isEmpty || showModel || profile?.chip != nil || profile?.peak != nil || model.metrics?.uptime != nil {
            section("基本信息") {
                if !details.brand.isEmpty { status("tag", "品牌", details.brand) }
                if showModel { status("smartphone", "设备型号", details.modelNumber) }
                if let chip = profile?.chip { status("cpu", "芯片型号", chip.replacing("Kirin ", with: "麒麟 ")) }
                if let peak = profile?.peak { status("speedometer", "最高主频", peak) }
                if let uptime = model.metrics?.uptime { status("clock", "开机时长", uptime) }
            }
        }
    }

    @ViewBuilder private func versionRow(_ version: String) -> some View {
        if model.developerMode {
            status("number", "系统版本", version)
        } else {
            Button { model.tapSystemVersion() } label: {
                HStack(spacing: 7) {
                    rowTitle("number", "系统版本").frame(width: 126, alignment: .leading)
                    Text(version).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if model.versionTaps >= 3 {
                        Text("再点 \(DesktopModel.tapsRequired - model.versionTaps) 次开启开发者模式")
                            .font(.callout).foregroundStyle(ink.muted)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 42)
            }
            .buttonStyle(HoverRow())
            .accessibilityHint("连续点按七次开启 ScreenMoor 开发者模式")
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
                section("硬件与处理器") {
                    if let hardware = extra.hardware { status("wrench.and.screwdriver", "硬件版本", hardware) }
                    if let board = extra.performance?.board { status("memorychip", "主板代号", board) }
                    if let arch = extra.architecture { status("cpu", "处理器架构", arch) }
                    if let cores = extra.processors { status("cpu", "进程可用核", String(cores)) }
                    if let abi = extra.abi { status("app", "应用 ABI", abi) }
                }
            }
            if extra.batteryHealth != nil || extra.technology != nil || extra.microvolts != nil {
                section("电池诊断") {
                    if let health = extra.batteryHealth { status("heart", "当前状态", health) }
                    if let type = extra.technology { status("battery.100", "电池类型", type) }
                    if let voltage = extra.microvolts {
                        status("bolt", "电池电压", String(format: "%.3f V", Double(voltage) / 1_000_000))
                    }
                }
            }
        }
        if let performance = extra.performance { frequencies(performance) }
        HStack(alignment: .top, spacing: 20) {
            if (extra.virtualWidth != nil && extra.virtualHeight != nil) ||
                (extra.physicalWidth != nil && extra.physicalHeight != nil) {
                section("显示参数") {
                    if let w = extra.virtualWidth, let h = extra.virtualHeight {
                        status("rectangle.inset.filled", "逻辑分辨率", "\(w) × \(h) vp")
                    }
                    if let w = extra.physicalWidth, let h = extra.physicalHeight {
                        status("ruler", "面板尺寸", "\(w) × \(h) mm")
                    }
                }
            }
            if let total = extra.swapTotalKiB, let free = extra.swapFreeKiB {
                section("交换空间") {
                    status("memorychip", "可用空间", DeviceMetrics.capacity(free))
                    status("internaldrive", "总容量", DeviceMetrics.capacity(total))
                }
            }
        }
    }

    @ViewBuilder private func frequencies(_ performance: DeviceMetrics.Performance) -> some View {
        if !performance.clusters.isEmpty || performance.gpuMinHz != nil {
            section("处理器频率范围") {
                HStack {
                    Text("调频策略").frame(width: 110, alignment: .leading)
                    Text("逻辑 CPU 编号").frame(maxWidth: .infinity, alignment: .leading)
                    Text("最低频率").frame(width: 112, alignment: .trailing)
                    Text("最高频率").frame(width: 112, alignment: .trailing)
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

    @ViewBuilder private func display(_ metrics: DeviceMetrics, _ modelNumber: String) -> some View {
        let cover = metrics.hardware?.coverResolution(model: modelNumber)
        if metrics.hasDisplay || cover != nil {
            section("屏幕信息") {
                if let w = metrics.width, let h = metrics.height {
                    status("rectangle", "当前分辨率", "\(w) × \(h)")
                }
                if let rate = metrics.refreshRate {
                    status("metronome", "当前刷新率", "\(rate) Hz")
                }
                if let fold = metrics.foldDescription {
                    status("rectangle.split.2x1", "折叠状态", fold)
                }
                if let cover, metrics.foldStatus != "FOLD" {
                    status("square", "外屏分辨率", cover)
                }
            }
        }
    }

    private func resources(_ metrics: DeviceMetrics) -> some View {
        HStack(alignment: .top, spacing: 28) {
            if let level = metrics.batteryPercent {
                let icon = "battery.\((level + 12) / 25 * 25)percent"
                gauge(icon, "电池电量", "\(level)%", detail: metrics.batteryDetail,
                      fraction: Double(level) / 100, tint: level < 20 ? .orange : ink.green)
            }
            if let free = metrics.storageFreeKiB, let total = metrics.storageTotalKiB, total > 0 {
                let used = metrics.storageUsedKiB.map { "已用 \(DeviceMetrics.capacity($0)) · " } ?? ""
                gauge("internaldrive", "可用存储", DeviceMetrics.capacity(free),
                      detail: used + "共 \(DeviceMetrics.capacity(total))", fraction: Double(free) / Double(total), tint: ink.blue)
                    .help("按手机数据分区统计，不含系统分区。")
            }
            if let available = metrics.memoryAvailableKiB, let total = metrics.memoryTotalKiB, total > 0 {
                gauge("memorychip", "可用内存", DeviceMetrics.capacity(available),
                      detail: "共 \(DeviceMetrics.capacity(total))", fraction: Double(available) / Double(total), tint: ink.blue)
                    .help("系统报告的可用内存和内存总量。")
            }
        }.padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func gauge(_ icon: String, _ name: String, _ value: String, detail: String,
                       fraction: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(name, systemImage: icon).foregroundStyle(ink.muted)
            Text(value).font(.system(size: 23, weight: .semibold)).monospacedDigit()
            GeometryReader { geometry in
                Capsule().fill(ink.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                    }
            }.frame(height: 5).padding(.vertical, 3).accessibilityHidden(true)
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var mirrorHint: String {
        switch phone.mirror {
        case "streaming": "在投屏窗口中，用 Mac 的键盘和鼠标操作手机。"
        case "connecting": "正在等待手机传回第一帧画面。"
        case "stopping": "断开后可以重新开始投屏。"
        case "failed", "no_video": "检查 USB 连接，解锁手机后结束投屏再试。"
        default: "解锁手机并回到桌面，即可在 Mac 上操作手机。"
        }
    }

    private var mirrorPage: some View {
        devicePage {
            Label(connection, systemImage: "cable.connector")
                .foregroundStyle(phone.online ? ink.green : ink.muted).fixedSize()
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
                    Text(mirrorHint).foregroundStyle(ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button { model.action("start") } label: {
                            Label(phone.inSession ? "查看投屏" : "开始投屏", systemImage: Page.mirror.symbol)
                        }.buttonStyle(WorkspaceAction(primary: true)).disabled(!phone.canProject)
                        if phone.inSession {
                            Button { model.action("stop") } label: {
                                Label("结束投屏", systemImage: "stop")
                            }.buttonStyle(WorkspaceAction())
                        }
                    }.padding(.top, 10)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Sketch(ink: ink)
                    .scaleEffect(1.45)
                    .frame(width: 188, height: 116)
            }
            .padding(26)
            .background(ink.side, in: RoundedRectangle(cornerRadius: 18))

            section("投屏窗口快捷键") {
                HStack(spacing: 38) {
                    VStack(spacing: 0) {
                        shortcut("chevron.left", "返回上一页", "⌘⌫")
                        shortcut("house", "回到桌面", "⇧⌘H")
                        shortcut("square.on.square", "最近任务", "⇧⌘O")
                    }
                    VStack(spacing: 0) {
                        shortcut("camera", "截取画面", "⇧⌘S")
                        shortcut("rotate.right", "旋转画面", "⌘R")
                        shortcut("pin", "窗口置顶", "⌘T")
                    }
                }.padding(.horizontal, 6)
            }
            Label("投屏时，手机仍按原来的设置自动息屏。", systemImage: "moon")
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
        HStack(spacing: 22) {
            Sketch(ink: ink)
            VStack(alignment: .leading, spacing: 6) {
                Text(connection)
                    .font(.system(size: 16, weight: .semibold))
                Text(connectionHint).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(minHeight: 140)
    }

    private var connectionHint: String {
        if phone.multiple { return "请断开其他手机，只保留要使用的这一台。" }
        if model.failed { return "请检查数据线，然后重新连接。" }
        if model.detecting { return "解锁手机，允许这台 Mac 进行 USB 调试。" }
        return "用数据线连接手机，在开发者选项中打开 USB 调试。"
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
