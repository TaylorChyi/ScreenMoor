import AppKit
import SwiftUI

enum WorkspaceLaunch {
    case normal, quietUpdate, automaticUSB

    init(arguments: [String]) {
        switch arguments {
        case ["--background-update"]: self = .quietUpdate
        case ["--background-connect"]: self = .automaticUSB
        default: self = .normal
        }
    }

    var showWorkspace: Bool { self == .normal }
    var deferInitialUSB: Bool { self == .quietUpdate }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let model = DesktopModel()
    var window: NSWindow!
    var launch = WorkspaceLaunch.normal
    private var appearance: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let generation = NSPasteboard.general.changeCount
        Task.detached(priority: .utility) { Scratch.reap(clipboard: generation) }
        let settings = InterfaceSettings.shared
        settings.onTheme = { NSApp.appearance = $0.appearance }
        settings.onLanguage = { [weak self] in
            self?.buildMenu()
            self?.model.languageChanged()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(localeChanged),
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        NSApp.appearance = settings.theme.appearance
        buildMenu()
        let main = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1056, height: 716),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window = main
        main.title = "ScreenMoor"
        main.titleVisibility = .hidden
        main.titlebarAppearsTransparent = true
        main.isReleasedWhenClosed = false
        main.delegate = self
        main.contentMinSize = NSSize(width: 830, height: 550)
        let view = NSHostingView(rootView: WorkspaceView(model: model))
        view.sizingOptions = []
        main.contentView = view
        main.center()
        main.setFrameAutosaveName("ScreenMoor")
        if launch.showWorkspace { main.makeKeyAndOrderFront(nil) }
        model.show = { [weak self] in self?.show() }
        appearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.model.appearanceChanged() }
        }
        model.workspaceVisible = main.occlusionState.contains(.visible)
        model.start(backgroundUpdate: launch.deferInitialUSB)
    }

    @objc private func localeChanged(_ notification: Notification) {
        InterfaceSettings.shared.refreshLanguage(Locale.preferredLanguages)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard let window, window.attachedSheet == nil, NSApp.modalWindow == nil,
              NSApp.keyWindow == nil || NSApp.keyWindow === window else { return }
        restoreWorkspace()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }
    func show() {
        NSApp.unhide(nil)
        restoreWorkspace()
        NSApp.activate(ignoringOtherApps: true)
    }
    private func restoreWorkspace() {
        model.resumeInitialConnection()
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.workspaceVisible = window.occlusionState.contains(.visible)
    }

    // Closing the workspace leaves the USB session, mirror and active transfers alone.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        Scratch.reap(exiting: true, clipboard: NSPasteboard.general.changeCount)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.hasActiveWork && !model.status.syncing else {
            model.notice = model.hasActiveWork
                ? ui("文件正在传输，完成后即可退出", "You can quit once the transfer finishes.")
                : ui("正在同步照片，完成或暂停后即可退出", "Finish or pause photo sync before quitting.")
            if !window.isVisible { restoreWorkspace() }
            return .terminateCancel
        }
        return model.shutdown { sender.reply(toApplicationShouldTerminate: true) } ? .terminateNow : .terminateLater
    }

    private func buildMenu() {
        let bar = NSMenu()
        func addMenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            bar.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        let app = addMenu("ScreenMoor")
        app.addItem(withTitle: ui("关于 ScreenMoor", "About ScreenMoor"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: ui("隐藏 ScreenMoor", "Hide ScreenMoor"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: ui("退出 ScreenMoor", "Quit ScreenMoor"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = addMenu(ui("编辑", "Edit"))
        edit.addItem(withTitle: ui("撤销", "Undo"), action: #selector(undo(_:)), keyEquivalent: "z")
        edit.addItem(withTitle: ui("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: ui("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: ui("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: ui("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = addMenu(ui("显示", "View"))
        for (i, page) in Page.allCases.enumerated() {
            let item = view.addItem(withTitle: page.title, action: #selector(selectPage(_:)), keyEquivalent: "\(i+1)")
            item.tag = i
            item.target = self
        }
        view.addItem(.separator())
        let sidebar = view.addItem(withTitle: ui("切换侧栏", "Toggle sidebar"), action: #selector(toggleSidebar), keyEquivalent: "s")
        sidebar.target = self
        sidebar.keyEquivalentModifierMask = [.control,.command]
        view.addItem(withTitle: ui("刷新当前页面", "Refresh Current Page"), action: #selector(refreshPage), keyEquivalent: "r").target = self
        let device = addMenu(ui("设备", "Device"))
        device.addItem(withTitle: ui("打开投屏", "Open Mirror"), action: #selector(startMirror), keyEquivalent: "p").target = self
        device.addItem(withTitle: ui("结束投屏", "Stop mirroring"), action: #selector(stopMirror), keyEquivalent: ".").target = self
        let syncItem = device.addItem(withTitle: ui("同步到照片", "Sync to Photos"), action: #selector(sync), keyEquivalent: "r")
        syncItem.keyEquivalentModifierMask = [.command, .shift]
        syncItem.target = self
        let windows = addMenu(ui("窗口", "Window"))
        windows.addItem(withTitle: ui("最小化", "Minimise"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: ui("关闭", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windows
        let help = addMenu(ui("帮助", "Help"))
        let guide = help.addItem(withTitle: ui("ScreenMoor 帮助", "ScreenMoor Help"), action: #selector(openGuide), keyEquivalent: "/")
        guide.keyEquivalentModifierMask = [.shift, .command]
        guide.target = self
        NSApp.helpMenu = help
        NSApp.mainMenu = bar
    }

    @objc func undo(_ sender: Any?) {
        guard window.isKeyWindow, !(window.firstResponder is NSTextView), model.page == .files else { return }
        Task { await model.undoLastFileEdit() }
    }

    @objc func copy(_ sender: Any?) {
        guard window.isKeyWindow, !model.showingHelp, model.page == .gallery else { return }
        model.galleryCopy.send()
    }

    @objc func openGuide() { model.showingHelp = true }
    @objc func toggleSidebar() { model.sidebar.toggle() }
    @objc func selectPage(_ item: NSMenuItem) { model.selectPage(Page.allCases[item.tag]) }
    @objc func startMirror() { model.action("start") }
    @objc func stopMirror() { model.action("stop") }
    @objc func refreshPage() { model.refresh(model.page) }
    @objc func sync() { model.syncPhotos() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let state = model.status
        switch item.action {
        case #selector(undo(_:)):
            return window.isKeyWindow && !model.showingHelp && model.page == .files
                && model.undoCount > 0 && !model.hasActiveWork && !(window.firstResponder is NSTextView)
        case #selector(NSText.copy(_:)): return !model.transferring && window.isKeyWindow && !model.showingHelp && model.page == .gallery && state.online
        case #selector(selectPage(_:)):
            item.state = !model.showingHelp && model.page == Page.allCases[item.tag] ? .on : .off
            return item.tag == 0 || state.online
        case #selector(refreshPage): return !model.showingHelp && model.page != .mirror
        case #selector(startMirror): return state.canProject && (!model.transferring || state.inSession)
        case #selector(stopMirror): return state.inSession
        case #selector(sync):
            item.title = state.syncTitle
            return state.supported
        default: return true
        }
    }
}

#if !DESKTOP_TEST
@main
private enum ScreenMoor {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst() == ["--mcp"] {
            let path = DesktopModel.core.path
            let args = [strdup(path),strdup("--mcp"),nil]
            execv(path,args)
            exit(1)
        }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.launch = WorkspaceLaunch(arguments: Array(CommandLine.arguments.dropFirst()))
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
