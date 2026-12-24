import AppKit
import SwiftUI

// Keep the workspace usable while the reader follows the instructions.
@MainActor
final class AppHelpWindow: NSObject, NSWindowDelegate {
    static let shared = AppHelpWindow()
    static var title: String { ui("ScreenMoor 帮助", "ScreenMoor Help") }
    private var window: NSWindow?

    func show(_ page: Page) {
        let panel: NSWindow
        if let window {
            panel = window
        } else {
            panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 796, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            panel.center()
            panel.setFrameAutosaveName("ScreenMoorHelp")
            window = panel
        }
        Self.load(page, in: panel)
        panel.makeKeyAndOrderFront(nil)
    }

    static func load(_ page: Page, in panel: NSWindow) {
        panel.title = title
        let host = NSHostingView(rootView: AppHelp(page: page))
        host.sizingOptions = []
        panel.contentView = host
        // Replacing a hosting view clears the window's previous minimum.
        panel.contentMinSize = NSSize(width: 700, height: 470)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct AppHelp: View {
    @State private var page: Page
    @State private var expanded: Set<Int>
    @Environment(\.colorScheme) private var scheme
    private var ink: Ink { Ink(dark: scheme == .dark) }

    init(page: Page, expanded: Set<Int> = []) {
        _page = State(initialValue: page)
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        GeometryReader { window in
            // The mark's visible ink starts 20 pt below the toolbar's top edge.
            columns(topInset: max(0, window.safeAreaInsets.top - 20))
        }
    }

    private func columns(topInset: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                WorkspaceToolbar(horizontalInset: 6) { WorkspaceBrand() }
                    .padding(.top, topInset).padding(.bottom, 11)
                Text(ui("使用帮助", "Help topics"))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(ink.muted)
                    .padding(.leading, 12).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                ForEach(Page.allCases, id: \.self) { item in
                    SidebarItem(item: item, title: HelpArticle.category(item), selected: item == page,
                                available: true, loading: false, hint: nil) {
                        guard page != item else { return }
                        expanded.removeAll()
                        page = item
                    } refresh: {}
                }
                Spacer(minLength: 12)
                Sketch(ink: ink, waiting: false)
                    .frame(maxWidth: .infinity).padding(.bottom, 28)
            }
            .padding(.horizontal, 11).frame(width: 202).background(ink.side)
            ink.line.frame(width: 1)
            article(HelpArticle.content(page))
                .padding(.top, topInset)
        }
        .environment(\.locale, Locale(identifier: InterfaceSettings.shared.effectiveLanguage.rawValue))
        .background(ink.paper).foregroundStyle(ink.text)
        .ignoresSafeArea()
    }

    private func article(_ content: HelpArticle) -> some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                Text(content.title).font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(content.steps.indices, id: \.self) { index in
                                let step = content.steps[index]
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Image(systemName: step.symbol).font(.system(size: 15, weight: .medium))
                                        .frame(width: 20).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(step.label).font(.system(size: 14, weight: .semibold))
                                        Text(step.detail).foregroundStyle(ink.muted).lineSpacing(2)
                                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20).background(ink.side, in: RoundedRectangle(cornerRadius: 16))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ui("常见问题", "Frequently asked questions"))
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.leading, 8).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
                            ForEach(content.questions.indices, id: \.self) { index in
                                question(content.questions[index], index: index).id(index)
                            }
                        }
                    }
                    .padding(.horizontal, 24).padding(.top, 4).padding(.bottom, 24)
                }
                .onChange(of: expanded) { old, new in
                    if let opened = new.subtracting(old).first { scroll.scrollTo(opened) }
                }
            }.id(page)
        }
    }

    private func question(_ entry: HelpArticle.Question, index: Int) -> some View {
        let open = expanded.contains(index)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { expanded.remove(index) } else { expanded.insert(index) }
            } label: {
                HStack(spacing: 10) {
                    Text(entry.title).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(ink.muted)
                        .frame(width: 14).accessibilityHidden(true)
                }
                .padding(.horizontal, 8).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(HoverRow())
            .accessibilityValue(open ? ui("已展开", "Expanded") : ui("已收起", "Collapsed"))
            if open {
                Text(entry.answer).lineSpacing(3).foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.leading, 8).padding(.trailing, 32).padding(.bottom, 12)
            }
        }
    }
}

struct HelpArticle {
    typealias Step = (symbol: String, label: String, detail: String)
    typealias Question = (title: String, answer: String)
    let title: String
    let steps: [Step]
    let questions: [Question]

    static func category(_ page: Page) -> String {
        switch page {
        case .overview: ui("连接与概览", "Connection")
        case .files: ui("文件传输", "File transfers")
        case .gallery, .mirror: page.title
        }
    }

    static func content(_ page: Page) -> Self {
        switch page {
        case .overview: connection
        case .gallery: gallery
        case .files: files
        case .mirror: mirror
        }
    }

    private static var connection: Self {
        Self(title: ui("连接手机", "Connect your phone"), steps: [
            ("cable.connector", ui("连接并授权", "Connect and authorise"),
             ui("在华为手机的开发者选项中开启 USB 调试。用数据线连接 Mac，解锁手机并允许这台 Mac 调试。",
                "Enable USB debugging in Developer options on your Huawei phone. Connect it to your Mac with a data cable, unlock it and authorise this Mac.")),
            ("arrow.up.arrow.down", ui("选择「传输文件」", "Choose File transfer"),
             ui("下拉手机通知栏，点按 USB 连接方式，选择「传输文件」。之后可以同时投屏和浏览文件。",
                "Open the USB notification on your phone and choose File transfer. You can now mirror and browse files at the same time.")),
            ("house", ui("查看设备信息", "Check the connection"),
             ui("在工作台按 ⌘1 打开「设备概览」。看到「USB 已连接」后，可查看电量、存储空间和系统信息。",
                "Press ⌘1 in the workspace to open Overview. Once it shows USB connected, check the battery, storage and system details."))
        ], questions: [
            (ui("选成了「仅充电」或「传输照片」怎么办？", "What if I chose charging or photo transfer?"),
             ui("拔下数据线重新连接，再选「传输文件」。选对后，「手机文件」页的提示会自动收起。日常切换投屏和文件浏览无需再拔线。",
                "Unplug and reconnect the cable, then choose File transfer. The tip in Phone files disappears. You can switch between mirroring and files without reconnecting.")),
            (ui("已插线，为什么仍显示未连接？", "Why does my phone still appear disconnected?"),
             ui("先只连接一台手机，确认数据线支持传输数据。解锁手机，检查 USB 调试是否开启，并留意手机上的授权弹窗。若工作台显示「重新连接」，点按重试。",
                "Connect just one phone with a data cable. Unlock it, check USB debugging and accept the prompt on the phone. Click Reconnect if it appears in the workspace.")),
            (ui("怎样刷新设备信息？", "How do I update device details?"),
             ui("把指针移到侧栏的「设备概览」，点右侧的刷新按钮。图库和文件也可以分别刷新。",
                "Move the pointer over Overview in the sidebar and click the refresh arrow. Phone gallery and Phone files have their own refresh buttons.")),
            (ui("侧栏收起来了，怎样再打开帮助？", "How do I open Help with the sidebar hidden?"),
             ui("在 Mac 菜单栏选「帮助」中的「ScreenMoor 帮助」，或按 ⇧⌘/。按 ⌃⌘S 可重新展开侧栏，在左下角切换语言和主题。",
                "Choose ScreenMoor Help from the Help menu or press ⇧⌘/. Press ⌃⌘S to show the sidebar and change the language or theme at the bottom."))
        ])
    }

    private static var mirror: Self {
        Self(title: ui("用 Mac 操控手机", "Control your phone from your Mac"), steps: [
            ("rectangle.on.rectangle", ui("打开投屏", "Start mirroring"),
             ui("连接后解锁手机，回到手机桌面等待自动投屏。也可以在工作台按 ⌘P，或在「手机投屏」里点「开始投屏」。",
                "Unlock your phone and return to its home screen for automatic mirroring. Or press ⌘P in the workspace or click Start mirroring in Screen mirror.")),
            ("cursorarrow", ui("点击、滚动和输入", "Click, scroll and type"),
             ui("在投屏窗口里点击或滚动，点进输入框后用 Mac 键盘打字。按 ⌘⌫ 返回上一页，按 ⇧⌘H 回到手机桌面。",
                "Click or scroll in the mirror window. Click a text field to type with your Mac keyboard. Press ⌘⌫ to go back or ⇧⌘H for the home screen.")),
            ("camera", ui("截图和旋转", "Capture or rotate the screen"),
             ui("把指针移到投屏窗口顶部，点工具栏的「更多」。在这个窗口按 ⇧⌘S 可截图，按 ⌘R 可旋转画面。",
                "Move the pointer to the top of the mirror window and click More. In this window, press ⇧⌘S for a screenshot or ⌘R to rotate."))
        ], questions: [
            (ui("为什么一直在等待画面？", "Why am I still waiting for a picture?"),
             ui("确认「设备概览」显示已连接，再解锁手机并回到桌面。手机会按原设置自动息屏。如果仍没有画面，在工作台按 ⌘. 结束投屏，再按 ⌘P 重开。",
                "Check the USB connection in Overview. Unlock the phone and return home. The usual auto-lock settings still apply. If needed, press ⌘. in the workspace to stop mirroring, then ⌘P to restart.")),
            (ui("提示「当前页面受保护」怎么办？", "What does “Protected screen” mean?"),
             ui("在手机上切到其他页面或回到桌面。保护提示消失后，投屏会自动恢复。",
                "Switch to another screen on your phone or return home. Mirroring resumes automatically when the protected screen is no longer active.")),
            (ui("怎样找回投屏窗口或工具栏？", "Where did the mirror window or toolbar go?"),
             ui("在程序坞选择 ScreenMoor Mirror，或在工作台点「查看投屏」。工具栏可以拖到窗口四边，指针移到停靠的边缘时会再次显示。",
                "Select ScreenMoor Mirror in the Dock or click View mirror in the workspace. Drag the toolbar to any window edge. Move the pointer to that edge to reveal it again.")),
            (ui("如何结束投屏，继续传文件？", "Can I stop mirroring and keep transferring files?"),
             ui("在投屏窗口按 ⌘W，或在工作台点「结束投屏」。保持数据线连接即可继续使用图库和手机文件。",
                "Press ⌘W in the mirror window or click Stop mirroring in the workspace. Leave the cable connected to keep using the gallery and files."))
        ])
    }

    private static var gallery: Self {
        Self(title: ui("浏览与保存原件", "Browse and save originals"), steps: [
            ("photo.on.rectangle", ui("浏览手机相册", "Browse albums"),
             ui("按 ⌘2 打开「手机图库」，从顶部选择相册。双击或按空格预览，用左右方向键翻看，按 Esc 返回。",
                "Press ⌘2 for Phone gallery and choose an album at the top. Double-click or press Space to preview. Use the arrow keys to browse and Esc to return.")),
            ("square.and.arrow.down", ui("把选中的原件存到 Mac", "Save a selection to your Mac"),
             ui("按住 ⌘ 多选，按住 ⇧ 连选。点「保存原件」存到「下载/ScreenMoor」，或点旁边的箭头另选文件夹。",
                "Hold ⌘ to select items or ⇧ for a range. Click Save originals to use Downloads/ScreenMoor or click the arrow to choose another folder.")),
            ("square.and.arrow.up", ui("把 Mac 上的图片传到手机", "Send pictures to your phone"),
             ui("先选目标相册，点「导入」，从照片图库或 Finder 选取图片。若选中「全部相册」，图片会存入手机的 ScreenMoor 相册。",
                "Choose a phone album, click Import and select pictures from Photos or Finder. With All albums selected, pictures go into the ScreenMoor album on your phone."))
        ], questions: [
            (ui("刚拍的照片为什么没出现？", "Why are my latest photos missing?"),
             ui("把指针移到侧栏的「手机图库」，点刷新按钮重新读取相册。刷新不会触发导入。仅存云端、隐藏或应用私有的项目可能无法显示。",
                "Hover over Phone gallery and click the refresh arrow to reload the albums without importing. Cloud-only, hidden or private items may be unavailable.")),
            (ui("怎样把新增原件同步到 Apple「照片」？", "How do I sync new originals to Apple Photos?"),
             ui("在「导入」中选「同步全部新增项目到 Apple 照片」。它会检查整个手机图库，把新增原件存入「华为手机」相簿。在工作台按 ⌘R 可开始或暂停同步。",
                "Under Import, choose Sync all new items to Apple Photos. This checks the entire phone gallery and adds new originals to the “华为手机” album. In the workspace, ⌘R starts or pauses sync.")),
            (ui("同步提示图库不可用怎么办？", "Why is the Photos library unavailable?"),
             ui("确认系统照片图库所在的硬盘已连接，并允许完整访问「照片」。将系统照片图库的完整路径单独写在 ~/.puralink/photos-library.path 中。只保存几张时，直接点「保存原件」即可，无需设置图库。",
                "Connect the drive holding your System Photo Library and allow full Photos access. Put the library’s absolute path on its own line in ~/.puralink/photos-library.path. Save originals works without setting up Photos.")),
            (ui("重复连接或删除照片会怎样？", "What happens if I reconnect or delete a photo?"),
             ui("同步会跳过已导入的原件。两端的删除互不影响。若从 Mac 删除了照片，导入记录仍会保留，可在手机图库里手动保存一份。",
                "Sync skips previously imported originals. Deleting a photo on one device leaves the other copy intact. If you deleted it on your Mac, save it again manually from Phone gallery."))
        ])
    }

    private static var files: Self {
        Self(title: ui("在手机和 Mac 之间传文件", "Transfer files"), steps: [
            ("square.and.arrow.up", ui("发到手机", "Send to your phone"),
             ui("按 ⌘3 打开「手机文件」，双击进入目标文件夹。从「访达」拖入文件，或点「发到手机」选取文件。",
                "Press ⌘3 for Phone files and double-click the destination folder. Drag a file in from Finder or click Send to phone.")),
            ("square.and.arrow.down", ui("存到 Mac", "Save to your Mac"),
             ui("选中文件，点「存到 Mac」选择保存位置，也可以拖回「访达」。传输完成前保持数据线连接。",
                "Select files and click Save to Mac to choose a destination, or drag them to Finder. Keep the cable connected until the transfer finishes.")),
            ("eye", ui("预览和编辑", "Preview or edit a file"),
             ui("双击文件或按空格快速查看。要编辑文档，右键选「存到下载并打开」，在「下载/ScreenMoor」中编辑本地副本。",
                "Double-click a file or press Space to preview. To edit a local copy in Downloads/ScreenMoor, right-click and choose Save to Downloads and Open."))
        ], questions: [
            (ui("需要等大视频传完才能播放吗？", "Do I have to download a whole video to watch it?"),
             ui("Mac 支持的 MP4、MOV、M4V 等视频可通过 USB 按需播放，拖动进度条就能跳转。其他需要完整副本才能预览的文件超过 64 MB 时，请先存到 Mac。",
                "Supported videos such as MP4, MOV and M4V stream over USB. Drag the playhead to jump ahead. For files over 64 MB that require a full copy to preview, save them to your Mac first.")),
            (ui("为什么找不到手机里的文件？", "Why can’t I find a file?"),
             ui("这里显示手机的公共文件，照片和视频也可以去「手机图库」查找。按 ⌘F 只搜索当前文件夹。若列表没更新，点侧栏「手机文件」旁的刷新按钮。",
                "This view shows public files. Look in Phone gallery for photos and videos. ⌘F searches only the current folder. To reload it, hover over Phone files and click the refresh arrow.")),
            (ui("怎样整理文件或处理重名？", "How do I organise files or resolve a name conflict?"),
             ui("按 ⇧⌘N 新建文件夹，把文件拖到目标文件夹即可移动。遇到重名时传输会停止，按 Return 改名或另选位置后重试。",
                "Press ⇧⌘N to create a folder. Drag files onto a folder to move them. A matching name stops the transfer. Press Return to rename the item or choose another destination.")),
            (ui("从手机删除后还能撤销吗？", "Can I undo a deletion?"),
             ui("不能。按 ⌘⌫ 并确认后，文件会从手机永久删除，不经过废纸篓。请先保存需要的副本。文件夹不能在这里删除。",
                "No. Confirming ⌘⌫ permanently deletes the file from your phone without using the Bin. Save a copy first if you need it. Folders cannot be deleted here."))
        ])
    }
}
