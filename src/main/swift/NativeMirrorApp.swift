import AppKit

/// Only the private workspace pipe can open or close a session. Input comes from the AppKit view.
struct MirrorCommand: Decodable {
    let op: String
    let serial, hdc: String?
    let automatic, dark, english: Bool?
    let text, name: String?
    let token: Int64?
    let multiple: Bool?
}

@MainActor
private final class MirrorDelegate: NSObject, NSApplicationDelegate {
    private let probe: Bool
    private var session: NativeMirrorSession?
    private var ending = false
    private let output = DispatchQueue(label: "mirror.events")
    private var pending = 0

    init(probe: Bool) { self.probe = probe }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The pipe is private and ordered. Back-pressure the reader instead of queueing unbounded work.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let decoder = JSONDecoder()
            while let line = readLine(), line.utf8.count <= 65536,
                  let command = try? decoder.decode(MirrorCommand.self, from: Data(line.utf8)) {
                DispatchQueue.main.sync { self?.receive(command) }
                if command.op == "close" { return }
            }
            DispatchQueue.main.async { self?.finish() }
        }
    }

    private func receive(_ command: MirrorCommand) {
        guard !ending else { return }
        if command.op == "close" { finish(); return }
        if let session {
            if command.op == "language", let english = command.english { menu(english) }
            session.command(command)
            return
        }
        guard command.op == "open", let serial = command.serial, let path = command.hdc, path.first == "/",
              let binary = Bundle.main.executableURL else { finish(); return }
        let resources = binary.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")
        // A pipe client may select the phone, never a bridge executable or build policy.
        let policy = Bundle.main.object(forInfoDictionaryKey: "ScreenMoorCapturePolicy") as? String
        let hasSDK = policy == "sdk-first" || policy == "extension-first"
        guard let device = try? NativeMirrorDevice(serial: serial, hdc: URL(fileURLWithPath: path),
            extensionURL: resources.appendingPathComponent("ScreenMoorCapture.so"),
            sdkURL: hasSDK ? resources.appendingPathComponent("MirrorSDK/bin/ScreenMoorSDK") : nil,
            preferExtension: policy == "extension-first") else { finish(); return }

        let english = command.english == true
        if !probe { menu(english) }
        let active = NativeMirrorSession(device: device, dark: command.dark == true, english: english,
            automatic: command.automatic != false, probe: probe, emit: { [weak self] in self?.send($0) })
        session = active
        active.onClose = { [weak self] in self?.finish() }
        active.start()
    }

    private func send(_ event: [String: Any]) {
        guard !ending, let data = try? JSONSerialization.data(withJSONObject: event),
              data.count <= 2_000_000 else { return }
        guard pending < 24 else { finish(); return }
        pending += 1
        output.async { [weak self] in
            do { try FileHandle.standardOutput.write(contentsOf: data + Data([10])) }
            catch { DispatchQueue.main.async { self?.finish() } }
            DispatchQueue.main.async { self?.pending -= 1 }
        }
    }

    private func menu(_ english: Bool) {
        let bar = NSMenu()
        let app = NSMenuItem()
        let window = NSMenuItem()
        bar.addItem(app)
        bar.addItem(window)
        app.submenu = NSMenu(title: "ScreenMoor Mirror")
        app.submenu?.addItem(withTitle: english ? "Quit ScreenMoor Mirror" : "退出 ScreenMoor Mirror",
                            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let windows = NSMenu(title: english ? "Window" : "窗口")
        windows.addItem(withTitle: english ? "Minimise" : "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: english ? "Stop mirroring" : "结束投屏", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.submenu = windows
        NSApp.mainMenu = bar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !probe { session?.focus() }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !probe, NSApp.keyWindow == nil, NSApp.modalWindow == nil { session?.focus() }
    }

    private func finish() {
        guard !ending else { return }
        ending = true
        guard let session else { NSApp.terminate(nil); return }
        session.close { [weak self] in
            self?.session = nil
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session != nil else { return .terminateNow }
        finish()
        return .terminateCancel
    }
}

#if !MIRROR_TEST
@main
#endif
struct MirrorApp {
    @MainActor static func main() {
        let args = CommandLine.arguments.dropFirst()
        guard args == ["--session"] || args == ["--probe"] else { return }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let delegate = MirrorDelegate(probe: args.first == "--probe")
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
