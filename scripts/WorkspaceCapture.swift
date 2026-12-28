import AppKit
import SwiftUI

// Built only with the localized demo sources in target/workspace-demo.
// No Core launch, device query, Photos import, visible window, or activation.
@main enum WorkspaceCapture {
    @MainActor static func main() throws {
        let lang = CommandLine.arguments.dropFirst().first ?? "zh"
        precondition(lang == "zh" || lang == "en")
        UserDefaults.standard.register(defaults: ["interfaceLanguage": lang])
        NSApplication.shared.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: "target/workspace-frames/\(lang)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let size = NSSize(width: 1056, height: 716)

        func render(_ name: String, page: Page = .overview, dark: Bool = false,
                    connected: Bool = false, mirror: String = "idle", syncing: Bool = false,
                    photos: String? = nil, checked: String = "", selected: Bool = false,
                    uploaded: Bool = false, fileSelected: Bool = false, notice: String = "") throws {
            DemoData.selected = selected
            DemoData.fileUploaded = uploaded
            DemoData.fileSelected = fileSelected
            let model = DesktopModel()
            var sample = PhoneStatus()
            sample.session = 1
            sample.model = connected ? (lang == "en" ? "Demo phone" : "演示手机") : ""
            if connected {
                sample.details = .init(brand: "HUAWEI", modelNumber: "DEMO-01", system: "HarmonyOS", osVersion: "6.0.0")
            }
            sample.online = connected
            sample.supported = connected
            sample.mirror = mirror
            sample.syncing = syncing
            if let photos { sample.photos = photos }
            sample.checked = checked
            model.receive(try JSONEncoder().encode(sample))
            model.page = page
            model.notice = notice
            if page == .gallery {
                var previewsReady = false
                Task { @MainActor in
                    for asset in DemoData.assets.prefix(4) {
                        let tile = await model.previews.image(for: asset, edge: PreviewStore.tileEdge)
                        precondition(tile != nil, "Missing sample thumbnail")
                    }
                    previewsReady = true
                }
                let deadline = Date(timeIntervalSinceNow: 5)
                while !previewsReady && Date() < deadline {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
                }
                precondition(previewsReady, "Demo previews did not load")
            }
            let scheme: ColorScheme = dark ? .dark : .light
            let view = NSHostingView(rootView: WorkspaceView(model: model)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: lang == "en" ? "en_US" : "zh_CN")))
            view.sizingOptions = []
            view.frame = NSRect(origin: .zero, size: size)
            let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            panel.contentView = view
            precondition(!panel.isVisible && !panel.isKeyWindow)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: page == .gallery ? 0.55 : 0.30))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw NSError(domain: "WorkspaceCapture", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Offscreen render failed"])
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "WorkspaceCapture", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
            }
            try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
            precondition(!panel.isVisible && !panel.isKeyWindow)
        }

        let checking = lang == "en" ? "Checking the phone gallery" : "正在检查手机图库"
        let syncing = lang == "en" ? "Importing to Apple Photos · 3 / 4 · 2 new" : "正在同步到 Apple 照片 · 3 / 4 · 新增 2"
        let done = lang == "en" ? "4 new · 0 existing · 3 photos and 1 video in album" : "新增 4 项 · 已有 0 项 · 相簿 3 张照片、1 个视频"
        let duplicate = lang == "en" ? "0 new · 4 existing · 3 photos and 1 video in album" : "新增 0 项 · 已有 4 项 · 相簿 3 张照片、1 个视频"
        let justNow = lang == "en" ? "just now" : "刚刚"
        try render("01-waiting")
        try render("02-connecting", page: .mirror, connected: true, mirror: "connecting", syncing: true, photos: checking)
        try render("mirror", page: .mirror, connected: true, mirror: "streaming")
        try render("mirror-dark", page: .mirror, dark: true, connected: true)
        try render("checking", page: .gallery, connected: true, syncing: true, photos: checking)
        try render("03-syncing", page: .gallery, connected: true, mirror: "streaming", syncing: true, photos: syncing)
        try render("04-complete", page: .gallery, connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("light", connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("overview-dark", dark: true, connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("dark", page: .gallery, dark: true, connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("05-gallery", page: .gallery, connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("06-selected", page: .gallery, connected: true, mirror: "streaming", photos: done, checked: justNow, selected: true)
        try render("07-files", page: .files, connected: true, mirror: "streaming", photos: done, checked: justNow)
        try render("08-uploaded", page: .files, connected: true, mirror: "streaming", photos: done, checked: justNow,
                   uploaded: true, notice: lang == "en" ? "Trip.pdf sent to the phone" : "Trip.pdf 已发到手机")
        try render("08-selected", page: .files, connected: true, mirror: "streaming", photos: done, checked: justNow,
                   uploaded: true, fileSelected: true)
        try render("09-downloaded", page: .files, connected: true, mirror: "streaming", photos: done, checked: justNow,
                   uploaded: true, notice: lang == "en" ? "Trip.pdf saved to Mac" : "Trip.pdf 已存到 Mac")
        try render("10-duplicate", page: .gallery, connected: true, mirror: "streaming", photos: duplicate, checked: justNow)
        // Exercise the expanded picker with mixed-length names and counts, using only demo media.
        let groups = lang == "en"
            ? ["Camera", "Downloads", "Huawei Share", "Screen recordings", "Screenshots", "Travel"]
            : ["相机", "下载", "Huawei Share", "屏幕录制", "截图", "旅行"]
        for (group, count) in zip(groups, [106, 7, 21, 3, 32, 14]) {
            for index in 0..<count {
                DemoData.assets.append(MediaAsset(album: group, name: "demo-\(index).png", video: false,
                                                  size: 502210, modified: 1766000000 - Int64(index)))
            }
        }
        DemoData.openAlbum = AlbumMenuSelection.allAlbums
        try render("albums", page: .gallery, connected: true)
        DemoData.openAlbum = DemoData.assets[0].album
        try render("albums-dark", page: .gallery, dark: true, connected: true)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: { $0.isKeyWindow }),
                     "Capture activated a window")
        print("\(lang): private-data-free SwiftUI frames saved to \(output.path)")
    }
}
