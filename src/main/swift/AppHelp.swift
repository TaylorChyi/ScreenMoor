import SwiftUI

struct AppHelp: View {
    @State private var page: Page
    @Environment(\.colorScheme) private var scheme
    private var ink: Ink { Ink(dark: scheme == .dark) }

    init(origin: Page) {
        _page = State(initialValue: origin)
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceToolbar {
                Text(ui("帮助", "Help")).font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { item in
                    let selected = item == page
                    Button {
                        guard !selected else { return }
                        page = item
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.symbol).accessibilityHidden(true)
                            Text(HelpArticle.category(item))
                        }
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? ink.text : ink.muted)
                        .frame(maxWidth: .infinity, minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(HoverRow(selected: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 12)
            ScrollView {
                HelpPlayer(article: HelpArticle.content(page), ink: ink)
                    .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 24)
            }.id(page)
        }
    }
}

struct HelpArticle {
    typealias Topic = (demo: HelpDemo, symbol: String, label: String, detail: String)
    let topics: [Topic]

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
        Self(topics: [
            (.authorise, "cable.connector", ui("怎样连接并授权？", "How do I connect my phone?"),
             ui("在华为手机的开发者选项中开启 USB 调试。用数据线连接 Mac，解锁手机并允许这台 Mac 调试。",
                "Enable USB debugging in Developer options on your Huawei phone. Connect it to your Mac with a data cable, unlock it and authorise this Mac.")),
            (.usb, "arrow.up.arrow.down", ui("怎样开启文件传输？", "How do I enable file transfer?"),
             ui("下拉手机通知栏，点按 USB 连接方式，选择「传输文件」。之后可以同时投屏和浏览文件。",
                "Open the USB notification on your phone and choose File transfer. You can now mirror and browse files at the same time.")),
            (.status, "house", ui("在哪里看电量和存储空间？", "Where are battery and storage details?"),
             ui("在工作台按 ⌘1 打开「设备概览」。看到「USB 已连接」后，可查看电量、存储空间和系统信息。",
                "Press ⌘1 in the workspace to open Overview. Once it shows USB connected, check the battery, storage and system details.")),
            (.replug, "powerplug", ui("USB 模式选错了怎么办？", "How do I change USB mode?"),
             ui("拔下数据线重新连接，再选「传输文件」。选对后，「手机文件」页的提示会自动收起。日常切换投屏和文件浏览无需再拔线。",
                "Unplug and reconnect the cable, then choose File transfer. The tip in Phone files disappears. You can switch between mirroring and files without reconnecting.")),
            (.offline, "exclamationmark.circle", ui("插了线，为什么没连上？", "Why is my phone offline?"),
             ui("先只连接一台手机，确认数据线支持传输数据。解锁手机，检查 USB 调试是否开启，并留意手机上的授权弹窗。若工作台显示「重新连接」，点按重试。",
                "Connect just one phone with a data cable. Unlock it, check USB debugging and accept the prompt on the phone. Click Reconnect if it appears in the workspace.")),
            (.refresh, "arrow.clockwise", ui("怎样刷新设备信息？", "How do I refresh device details?"),
             ui("把指针移到侧栏的「设备概览」，点右侧的刷新按钮。图库和文件也可以分别刷新。",
                "Move the pointer over Overview in the sidebar and click the refresh arrow. Phone gallery and Phone files have their own refresh buttons.")),
            (.sidebar, "sidebar.left", ui("侧栏收起后怎么打开帮助？", "How do I open Help without the sidebar?"),
             ui("在 Mac 菜单栏选「帮助」中的「ScreenMoor 帮助」，或按 ⇧⌘/。按 ⌃⌘S 可重新展开侧栏，在左下角切换语言和主题。",
                "Choose ScreenMoor Help from the Help menu or press ⇧⌘/. Press ⌃⌘S to show the sidebar and change the language or theme at the bottom."))
        ])
    }

    private static var mirror: Self {
        Self(topics: [
            (.start, "rectangle.on.rectangle", ui("怎样开始投屏？", "How do I start mirroring?"),
             ui("连接后解锁手机，回到手机桌面等待自动投屏。也可以在工作台按 ⌘P，或在「手机投屏」里点「开始投屏」。",
                "Unlock your phone and return to its home screen for automatic mirroring. Or press ⌘P in the workspace or click Start mirroring in Screen mirror.")),
            (.control, "cursorarrow", ui("怎样用 Mac 操控手机？", "How do I control my phone?"),
             ui("双指横滑或竖滑控制手机，点输入框后可打字。捏合缩放 Mac 上的画面，按住 ⇧ 拖动查看，⌘0 还原。⌘⌫ 返回，⇧⌘H 回桌面。",
                "Swipe with two fingers or click a field to type. Pinch to zoom on Mac, Shift-drag to pan and press ⌘0 to reset. ⌘⌫ goes back and ⇧⌘H goes home.")),
            (.capture, "camera", ui("怎样截图和旋转画面？", "How do I capture or rotate the screen?"),
             ui("把指针移到投屏窗口顶部，点工具栏的「更多」。在这个窗口按 ⇧⌘S 可截图，按 ⌘R 可旋转画面。",
                "Move the pointer to the top of the mirror window and click More. In this window, press ⇧⌘S for a screenshot or ⌘R to rotate.")),
            (.waiting, "hourglass", ui("为什么一直在等待画面？", "Why am I still waiting for a picture?"),
             ui("确认「设备概览」显示已连接，再解锁手机并回到桌面。手机会按原设置自动息屏。如果仍没有画面，在工作台按 ⌘. 结束投屏，再按 ⌘P 重开。",
                "Check the USB connection in Overview. Unlock the phone and return home. The usual auto-lock settings still apply. If needed, press ⌘. in the workspace to stop mirroring, then ⌘P to restart.")),
            (.privacy, "lock", ui("页面受保护怎么办？", "What if the screen is protected?"),
             ui("在手机上切到其他页面或回到桌面。保护提示消失后，投屏会自动恢复。",
                "Switch to another screen on your phone or return home. Mirroring resumes automatically when the protected screen is no longer active.")),
            (.toolbar, "menubar.rectangle", ui("找不到投屏窗口或工具栏？", "Where is the mirror or toolbar?"),
             ui("在程序坞选择 ScreenMoor Mirror，或在工作台点「查看投屏」。工具栏可以拖到窗口四边，指针移到停靠的边缘时会再次显示。",
                "Select ScreenMoor Mirror in the Dock or click View mirror in the workspace. Drag the toolbar to any window edge. Move the pointer to that edge to reveal it again.")),
            (.stop, "stop.circle", ui("结束投屏还能传文件吗？", "Can transfers continue after mirroring?"),
             ui("在投屏窗口按 ⌘W，或在工作台点「结束投屏」。保持数据线连接即可继续使用图库和手机文件。",
                "Press ⌘W in the mirror window or click Stop mirroring in the workspace. Leave the cable connected to keep using the gallery and files."))
        ])
    }

    private static var gallery: Self {
        Self(topics: [
            (.browse, "photo.on.rectangle", ui("怎样浏览手机相册？", "How do I browse albums?"),
             ui("按 ⌘2 打开「手机图库」，从顶部选择相册。双击或按空格预览，用左右方向键翻看，按 Esc 返回。",
                "Press ⌘2 for Phone gallery and choose an album at the top. Double-click or press Space to preview. Use the arrow keys to browse and Esc to return.")),
            (.save, "square.and.arrow.down", ui("怎样把原件存到 Mac？", "How do I save originals to my Mac?"),
             ui("按住 ⌘ 多选，按住 ⇧ 连选。拖动选中项到访达可批量保存。点「存到 Mac」存到「下载/ScreenMoor」，或点旁边的箭头另选文件夹。",
                "Hold ⌘ to select items or ⇧ for a range. Drag the selection to Finder. Click Save to Mac to use Downloads/ScreenMoor or click the arrow to choose another folder.")),
            (.add, "square.and.arrow.up", ui("怎样把照片传到手机？", "How do I send photos to my phone?"),
             ui("先选目标相册，点「发到手机」，从照片图库或 Finder 选取图片。若选中「全部相册」，图片会存入手机的 ScreenMoor 相册。",
                "Choose a phone album, click Send to Phone and select pictures from Photos or Finder. With All albums selected, pictures go into the ScreenMoor album on your phone.")),
            (.latest, "arrow.clockwise", ui("为什么看不到刚拍的照片？", "Where are my latest photos?"),
             ui("把指针移到侧栏的「手机图库」，点刷新按钮重新读取相册。刷新不会触发导入。仅存云端、隐藏或应用私有的项目可能无法显示。",
                "Hover over Phone gallery and click the refresh arrow to reload the albums without importing. Cloud-only, hidden or private items may be unavailable.")),
            (.sync, "arrow.triangle.2.circlepath", ui("怎样同步到 Apple「照片」？", "How do I sync to Apple Photos?"),
             ui("点图库底部的「同步到照片」，把全部相册的新增原件存入「华为手机」。⇧⌘R 开始或暂停同步，⌘R 只刷新当前页。",
                "Click Sync to Photos at the bottom of the gallery. New originals from all albums go to “华为手机” in Photos. ⇧⌘R starts or pauses sync. ⌘R refreshes the current page.")),
            (.library, "externaldrive", ui("照片图库不可用怎么办？", "Why is my library unavailable?"),
             ui("确认系统照片图库所在的硬盘已连接，并允许完整访问「照片」。将系统照片图库的完整路径单独写在 ~/.puralink/photos-library.path 中。只保存几张时，直接点「存到 Mac」即可，无需设置图库。",
                "Connect the drive holding your System Photo Library and allow full Photos access. Put the library’s absolute path on its own line in ~/.puralink/photos-library.path. Save to Mac works without setting up Photos.")),
            (.copies, "square.on.square", ui("会重复导入或同步删除吗？", "Are duplicates or deletions synced?"),
             ui("同步会跳过已导入的原件。两端的删除互不影响。若从 Mac 删除了照片，导入记录仍会保留，可在手机图库里手动保存一份。",
                "Sync skips previously imported originals. Deleting a photo on one device leaves the other copy intact. If you deleted it on your Mac, save it again manually from Phone gallery."))
        ])
    }

    private static var files: Self {
        Self(topics: [
            (.upload, "square.and.arrow.up", ui("怎样发文件到手机？", "How do I send files to my phone?"),
             ui("按 ⌘3 打开「手机文件」，双击进入目标文件夹。从「访达」拖入文件，或点「发到手机」选取文件。",
                "Press ⌘3 for Phone files and double-click the destination folder. Drag a file in from Finder or click Send to phone.")),
            (.download, "square.and.arrow.down", ui("怎样把文件存到 Mac？", "How do I save files to my Mac?"),
             ui("选中文件，点「存到 Mac」选择保存位置，也可以拖回「访达」。可切页浏览，取消剩余项或仅重试失败项。请保持连接。",
                "Select files and click Save to Mac to choose a destination, or drag them to Finder. Keep the cable connected. You can browse, cancel remaining items or retry failed items.")),
            (.edit, "eye", ui("怎样预览和编辑文档？", "How do I preview or edit a file?"),
             ui("双击文件或按空格快速查看。要编辑文档，右键选「存到下载并打开」，在「下载/ScreenMoor」中编辑本地副本。",
                "Double-click a file or press Space to preview. To edit a local copy in Downloads/ScreenMoor, right-click and choose Save to Downloads and Open.")),
            (.stream, "play.rectangle", ui("大视频要先下载吗？", "Must I download videos first?"),
             ui("Mac 支持的 MP4、MOV、M4V 等视频可通过 USB 按需播放，拖动进度条就能跳转。其他需要完整副本才能预览的文件超过 64 MB 时，请先存到 Mac。",
                "Supported videos such as MP4, MOV and M4V stream over USB. Drag the playhead to jump ahead. For files over 64 MB that require a full copy to preview, save them to your Mac first.")),
            (.search, "magnifyingglass", ui("为什么找不到文件？", "Why can’t I find a file?"),
             ui("这里显示手机的公共文件，照片和视频也可以去「手机图库」查找。按 ⌘F 只搜索当前文件夹。若列表没更新，点侧栏「手机文件」旁的刷新按钮。",
                "This view shows public files. Look in Phone gallery for photos and videos. ⌘F searches only the current folder. To reload it, hover over Phone files and click the refresh arrow.")),
            (.organise, "folder.badge.plus", ui("怎样整理文件和处理重名？", "How do I move or rename files?"),
             ui("按 ⇧⌘N 新建文件夹，把文件拖到目标文件夹即可移动。遇到重名时传输会停止，按 Return 改名或另选位置后重试。",
                "Press ⇧⌘N to create a folder. Drag files onto a folder to move them. A matching name stops the transfer. Press Return to rename the item or choose another destination.")),
            (.delete, "trash", ui("删除文件能撤销吗？", "Can I undo a deletion?"),
             ui("不能。按 ⌘⌫ 并确认后，文件会从手机永久删除，不经过废纸篓。请先保存需要的副本。文件夹不能在这里删除。",
                "No. Confirming ⌘⌫ permanently deletes the file from your phone without using the Bin. Save a copy first if you need it. Folders cannot be deleted here."))
        ])
    }
}
