import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let model = DesktopModel()
    var window: NSWindow!
    var backgroundUpdate = false
    private var appearance: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        if !backgroundUpdate { main.makeKeyAndOrderFront(nil) }
        model.show = { [weak self] in self?.show() }
        appearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.model.appearanceChanged() }
        }
        model.start(backgroundUpdate: backgroundUpdate)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func show() {
        model.resumeInitialConnection()
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.transferring else {
            model.notice = "文件正在传输，完成后即可退出"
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
        app.addItem(withTitle: "关于 ScreenMoor", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 ScreenMoor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 ScreenMoor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = addMenu("编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = addMenu("显示")
        for (i, page) in Page.allCases.enumerated() {
            let item = view.addItem(withTitle: page.rawValue, action: #selector(selectPage(_:)), keyEquivalent: "\(i+1)")
            item.tag = i
            item.target = self
        }
        view.addItem(.separator())
        let sidebar = view.addItem(withTitle: "切换侧栏", action: #selector(toggleSidebar), keyEquivalent: "s")
        sidebar.target = self
        sidebar.keyEquivalentModifierMask = [.control,.command]
        let device = addMenu("设备")
        device.addItem(withTitle: "打开投屏", action: #selector(startMirror), keyEquivalent: "p").target = self
        device.addItem(withTitle: "结束投屏", action: #selector(stopMirror), keyEquivalent: ".").target = self
        device.addItem(withTitle: "立即同步", action: #selector(sync), keyEquivalent: "r").target = self
        let windows = addMenu("窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    @objc func toggleSidebar() { model.sidebar.toggle() }
    @objc func selectPage(_ item: NSMenuItem) { model.page = Page.allCases[item.tag]; model.notice = "" }
    @objc func startMirror() { model.action("start") }
    @objc func stopMirror() { model.action("stop") }
    @objc func sync() { model.action("sync") }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard !model.transferring else { return false }
        let state = model.status
        switch item.action {
        case #selector(selectPage(_:)):
            item.state = model.page == Page.allCases[item.tag] ? .on : .off
            return item.tag == 0 || state.online
        case #selector(startMirror): return state.canProject
        case #selector(stopMirror): return state.inSession
        case #selector(sync):
            item.title = state.syncing ? "暂停同步" : "立即同步"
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
        delegate.backgroundUpdate = CommandLine.arguments.dropFirst() == ["--background-update"]
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
