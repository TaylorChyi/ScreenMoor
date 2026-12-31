import SwiftUI
import Foundation
import CryptoKit

@main
enum DesktopTest {
    @MainActor static func checkDeviceMetrics() throws {
        let json = Data(#"""
            {"batteryPercent":71,"chargingStatus":1,"temperatureTenths":298,
             "storageTotalKiB":235000000,"storageFreeKiB":190000000,"storageUsedKiB":44000000,
             "memoryTotalKiB":11600000,"memoryAvailableKiB":0,"width":1260,"height":2720,
             "refreshRate":90,"foldStatus":"EXPAND","systemVersion":"7.0.0","uptimeMinutes":1501,
             "diagnostics":{"architecture":"aarch64","kernel":null,"apiVersion":23,"health":1}}
            """#.utf8)
        var metrics = try JSONDecoder().decode(DeviceMetrics.self, from: json)
        precondition(metrics.batteryDetail == "充电中 · 29.8 °C")
        precondition(metrics.hasDisplay && metrics.foldDescription == "已展开")
        var panel = metrics
        panel.hardware = .init(chip: nil, maxKHz: nil, width: 980, height: 980)
        precondition(panel.foldedResolution == nil)
        panel.foldStatus = "FOLD"
        panel.width = 2360
        panel.height = 1040
        precondition(panel.foldedResolution == "1040 × 2360")
        panel.width = 1040
        precondition(panel.foldedResolution == "1040 × 1040")
        for state in ["HALF_FOLD", "EXPAND_BOTH", "HALF_BOTH", "FOLD_EXPAND", "HALF_EXPAND", "EXPAND_HALF", "FOLD_HALF"] {
            panel.foldStatus = state
            precondition(panel.foldDescription != nil && panel.foldedResolution == nil)
        }
        panel.foldStatus = nil
        precondition(panel.foldDescription == nil && panel.foldedResolution == nil && panel.hasDisplay)
        precondition(metrics.diagnostics?.apiVersion == 23 && metrics.diagnostics?.kernel == nil)
        precondition(metrics.systemVersion == "7.0.0" && metrics.uptime == "1 天 1 小时 1 分钟")
        precondition(metrics.diagnostics?.batteryHealth == "正常")
        precondition(metrics.memoryAvailableKiB == 0 && DeviceMetrics.capacity(0) == "0 MB")
        precondition(DeviceMetrics.capacity(1_000_000) == "1.0 GB")
        precondition(DeviceMetrics.capacity(190_000_000) == "194.6 GB")
        metrics.chargingStatus = 3
        metrics.temperatureTenths = nil
        precondition(metrics.batteryDetail == "已充满")
        let partial = try JSONDecoder().decode(DeviceMetrics.self, from: Data(#"{"foldStatus":"UNKNOWN"}"#.utf8))
        precondition(!partial.hasDisplay && partial.batteryDetail.isEmpty)

        let suite = "ScreenMoor.Tests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let settings = InterfaceSettings(defaults: preferences)
        precondition(settings.language == .system && settings.theme == .system && settings.theme.appearance == nil)
        var updates = 0
        settings.onLanguage = { updates += 1 }
        settings.refreshLanguage(["fr-FR", "zh-Hans-CN", "en-GB"])
        precondition(settings.effectiveLanguage == .zh)
        updates = 0
        settings.refreshLanguage(["en-GB", "zh-Hans"])
        precondition(settings.effectiveLanguage == .en && updates == 1)
        precondition(InterfaceLanguage.preferred(in: ["fr"]) == .en)
        var applied = false
        settings.onTheme = { applied = $0 == .dark }
        settings.theme = .dark
        settings.language = .en
        settings.refreshLanguage(["zh-Hant-TW"])
        precondition(settings.effectiveLanguage == .en && updates == 2)
        let restored = InterfaceSettings(defaults: preferences)
        precondition(applied && restored.theme == .dark && restored.language == .en)
        restored.theme = .light
        precondition(InterfaceSettings(defaults: preferences).theme == .light)
        settings.language = .system
        settings.theme = .system
        precondition(settings.effectiveLanguage == .zh)
        let automatic = InterfaceSettings(defaults: preferences)
        precondition(automatic.language == .system && automatic.theme == .system)
        let model = DesktopModel(preferences: preferences)
        model.tapSystemVersion(at: 0)
        precondition(!model.developerMode && model.versionTaps == 0)
        model.receive(try JSONEncoder().encode(PhoneStatus(session: 1, online: true, supported: true)))
        for i in 1...6 { model.tapSystemVersion(at: Double(i)) }
        precondition(!model.developerMode && model.versionTaps == 6)
        model.tapSystemVersion(at: 9)
        precondition(model.versionTaps == 1)
        model.page = .gallery
        model.page = .overview
        precondition(model.versionTaps == 0)
        for i in 10...16 { model.tapSystemVersion(at: Double(i)) }
        precondition(model.developerMode && model.versionTaps == 0)
        model.attachment(0)
        precondition(model.developerMode && model.metrics == nil)
        let relaunched = DesktopModel(preferences: preferences)
        precondition(relaunched.developerMode)
        relaunched.exitDeveloperMode()
        precondition(!relaunched.developerMode && !DesktopModel(preferences: preferences).developerMode)
    }

    static func checkGalleryLayout() {
        let empty = GalleryLayout(width: 0, count: 0, ratios: [:])
        precondition(empty.height == 0 && empty.visibleIndices(in: 0...500).isEmpty)

        let ratios: [Int: CGFloat] = [0: 2, 1: 0.6, 2: 1, 3: 1.5, 12: 10, 90: 0.1, 209: 2]
        let gallery = GalleryLayout(width: 793, count: 210, ratios: ratios)
        let frames = gallery.frames
        let viewport = CGSize(width: 793, height: 537)
        let scrollY = frames[209].midY - 240
        let origin = gallery.previewOrigin(209, viewport: viewport, scrollY: scrollY)!
        precondition(origin.offset.width == frames[209].midX - viewport.width / 2)
        precondition(origin.offset.height == 240 - viewport.height / 2)
        precondition(origin.scale == frames[209].height / viewport.height)
        precondition(gallery.previewOrigin(0, viewport: viewport, scrollY: scrollY) == nil)
        precondition(gallery.previewOrigin(210, viewport: viewport, scrollY: 0) == nil)
        precondition(gallery.previewOrigin(0, viewport: .zero, scrollY: 0) == nil)
        precondition(frames.prefix(4).allSatisfy { $0.minY == 0 })
        precondition(frames[4].minX == frames[1].minX && frames[4].minY < frames[0].maxY)
        precondition(frames[4].minY > frames[1].maxY)
        precondition(gallery.height == frames.map(\.maxY).max())
        precondition(gallery.visibleIndices(in: 0...537).count < 20)
        precondition(gallery.visibleIndices(in: (gallery.height - 537)...gallery.height).contains(209))
        let narrow = GalleryLayout(width: 567, count: 210, ratios: ratios)
        precondition(narrow.frames.filter { $0.minY == 0 }.count == 3)
        let small = GalleryLayout(width: 793, count: 210, ratios: ratios, zoom: -3)
        let large = GalleryLayout(width: 567, count: 210, ratios: ratios, zoom: 2)
        precondition(small.columns == 7 && large.columns == 1)
        for layout in [gallery, narrow, small, large] {
            var seen = Set<Int>()
            for y in stride(from: CGFloat.zero, to: layout.height, by: 257) {
                let range = y...(y + 537)
                let indices = layout.visibleIndices(in: range)
                let expected = layout.frames.indices.filter {
                    let frame = layout.frames[$0]
                    return range.overlaps(frame.minY...frame.maxY)
                }
                precondition(indices == expected)
                seen.formUnion(indices)
            }
            precondition(seen == Set(0..<210))
        }
    }

    static func checkAlbumMenu() {
        let assets = ["Trip 10", "Trip 2", "Trip 2"].enumerated().map { index, name in
            MediaAsset(album: name, name: "\(index)", video: index == 1, size: 1, modified: 1)
        }
        var menu = AlbumMenuSelection(assets: assets, current: "Trip 2")
        precondition(menu.choices.map(\.name) == ["全部相册", "Trip 2", "Trip 10"])
        precondition(menu.choices.map(\.count) == [3, 2, 1] && menu.selected == 1)
        var cursor: Int?
        var results: [String?] = []
        func press(_ key: KeyEquivalent) {
            _ = WorkspaceMenu.handle(key, cursor: &cursor, selected: menu.selected, count: menu.choices.count) { index in
                results.append(index.map { menu.choices[$0].name })
            }
        }
        press(.downArrow)
        press(.downArrow)
        precondition(cursor == 2 && menu.selected == 1 && results.isEmpty)
        press(.return)
        cursor = nil
        menu = AlbumMenuSelection(assets: assets, current: "Trip 2")
        press(.upArrow)
        press(.escape)
        cursor = nil
        menu = AlbumMenuSelection(assets: [], current: "Missing")
        press(.downArrow)
        press(.space)
        precondition(results == ["Trip 10", nil, "全部相册"])
        cursor = nil
        _ = WorkspaceMenu.handle(.downArrow, cursor: &cursor, selected: nil, count: 2) { _ in preconditionFailure() }
        precondition(cursor == 0)
        let actions = ["Photos", "Finder", "Sync"].map { MenuChoice(title: $0) {} }
        precondition(WorkspaceMenu(title: "Import", width: 250, items: actions, pinnedCount: 2).height == 119)
        precondition(WorkspaceMenu(title: "Import", width: 250, items: Array(actions.prefix(2)), pinnedCount: 2).height == 76)
        let panel = menu.panel { _ in }
        let size = CGSize(width: 830, height: 550)
        precondition(panel.origin(button: CGRect(x: 10, y: 500, width: 80, height: 32), in: size).y == 450)
        precondition(panel.origin(button: CGRect(x: 780, y: 50, width: 40, height: 32), in: size) == CGPoint(x: 588, y: 88))
    }

    @MainActor static func checkGalleryClipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let items = ["Camera", "Trips"].map {
            MediaAsset(album: $0, name: "旅行.jpg", video: false, size: 1, modified: 1)
        }
        var selection = GallerySelection()
        selection.select(0)
        precondition(selection.originals(in: items, previewing: false) == [items[0]])
        selection.select(1, modifiers: .command)
        precondition(selection.originals(in: items, previewing: false) == items)
        precondition(selection.originals(in: items, previewing: true) == [items[1]])
        for batch in [[items[1]], items] {
            var folder: URL?
            defer { if let folder { try? FileManager.default.removeItem(at: folder) } }
            try await FinderClipboard.copy(batch, board: board, change: board.changeCount) { _, asset, url in
                folder = url.deletingLastPathComponent()
                try Data(asset.album.utf8).write(to: url)
            }
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as! [URL]
            precondition(urls.count == batch.count)
            for (url, asset) in zip(urls, batch) {
                let data = try Data(contentsOf: url)
                precondition(data == Data(asset.album.utf8))
            }
            if batch.count == 2 { precondition(urls.last?.lastPathComponent == "旅行 2.jpg") }
        }
        var partial: URL?
        do {
            try await FinderClipboard.copy(items, board: board, change: board.changeCount) { _, _, url in
                partial = url
                try Data([1]).write(to: url)
                board.clearContents()
                board.setString("new", forType: .string)
            }
            preconditionFailure()
        } catch is DesktopError {
            precondition(board.string(forType: .string) == "new" && !FileManager.default.fileExists(atPath: partial!.path))
        }
    }

    static func checkGallerySelection() {
        var selection = GallerySelection()
        selection.select(2)
        selection.select(8, modifiers: .command)
        precondition(selection.indices == [2, 8] && selection.current == 8)
        selection.select(5, modifiers: .shift)
        precondition(selection.indices == IndexSet(integersIn: 5...8))
        selection.move(1, count: 10, extend: true)
        precondition(selection.indices == [6, 7, 8])
        selection.select(6, modifiers: .command)
        precondition(selection.indices == [7, 8] && selection.current == 8)
        selection.move(1, count: 10)
        selection.move(1, count: 10)
        precondition(selection.indices == [9] && selection.current == 9)
        selection.selectAll(count: 210)
        precondition(selection.indices.count == 210 && selection.indices.contains(209))
        selection.select(0)
        selection.select(0, modifiers: .command)
        precondition(selection.indices.isEmpty && selection.current == nil)
    }

    @MainActor private static func checkInteractionFlows() async throws {
        let model = DesktopModel()
        var state = PhoneStatus()
        for (summary, added) in [("正在检查手机图库", 0), ("正在同步到 Apple 照片 · 11 / 15 · 新增 3", 3),
                                 ("新增 0 项 · 已有 158 项", 0), ("新增 12 项 · 已有 5 项", 12),
                                 ("已暂停 · 新增 9 项", 0)] {
            state.photos = summary
            precondition(state.newPhotoCount == added)
        }
        state.photos = ""
        state.session = 5
        state.online = true
        state.supported = true
        state.syncing = true
        model.receive(try JSONEncoder().encode(state))
        let gallery = model.galleryVisit
        let files = model.fileVisit
        let photos = (0..<5).map {
            MediaAsset(album: "Camera", name: "photo\($0).jpg", video: false, size: 10, modified: 1)
        }
        gallery.assets = photos
        gallery.album = "Camera"
        gallery.kind = "照片"
        gallery.zoom = 1
        gallery.position.offset = 1000
        gallery.selection.select(1)
        gallery.selection.select(3, modifiers: .command)
        let drag = gallery.selection.dragIndices(from: 3)
        precondition(drag == [1, 3] && gallery.selection.dragIndices(from: 4) == [4])
        let promises = model.dragOriginals(drag, in: photos)
        precondition(promises.map { ($0.userInfo as? PhoneFilePromise)?.file.name } == ["photo1.jpg", "photo3.jpg"])
        gallery.selection.remap(from: photos, to: Array(photos.dropFirst()))
        precondition(gallery.selection.indices == [0, 2] && gallery.selection.current == 2)
        files.history.open("Download")
        files.history.current.query = "pdf"
        files.history.current.selection = ["Example.pdf"]
        files.scrollY = 432
        for _ in 0..<100 {
            model.selectPage(.gallery)
            model.selectPage(.files)
        }
        precondition(model.fileVisit === files && model.galleryVisit === gallery)
        precondition(files.history.current.query == "pdf" && files.scrollY == 432 && gallery.zoom == 1 && gallery.position.offset == 1000)
        let before = model.refreshID
        model.refresh(.files)
        precondition(model.refreshID != before && model.status.syncing && model.notice.isEmpty)
        precondition(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)
        state.session += 1
        model.receive(try JSONEncoder().encode(state))
        precondition(model.galleryVisit !== gallery && model.fileVisit !== files)
        precondition(model.galleryVisit.assets.isEmpty && model.fileVisit.history.current.folder.isEmpty)
        let batch = TransferBatch(total: 100)
        let success = TransferReceipt(succeeded: 1, total: 1, lastError: "", cancelled: false)
        for count in [0, 3] {
            let all = TransferBatch(total: count)
            await all.perform(isCurrent: { true }, name: String.init) { _ in
                precondition(!all.complete)
                return success
            }
            precondition(all.complete == (count > 0))
        }
        await batch.perform(isCurrent: { true }, name: String.init) { index in
            if index == 16 { throw DesktopError("offline") }
            if [2, 75].contains(index) { return TransferReceipt(succeeded: 0, total: 1, lastError: "conflict", cancelled: false) }
            return success
        }
        precondition(batch.finished && batch.succeeded == 97 && batch.failures.map(\.id) == [2, 16, 75])
        let failed = batch.failures.map(\.id)
        let upload = Request(op: "upload", folder: "Download", paths: (0..<100).map { "/tmp/\($0).jpg" })
        let retry = upload.subset(failed)
        precondition(retry.paths == ["/tmp/2.jpg", "/tmp/16.jpg", "/tmp/75.jpg"])
        precondition(retry.folder == "Download" && retry.count == 3 && retry.label(1) == "16.jpg")
        let export = Request(op: "export", items: photos.map(Request.Original.init), destination: "/tmp")
        precondition(export.subset([1, 4]).items?.map(\.name) == ["photo1.jpg", "photo4.jpg"])
        let staged = StagedPhotos()
        let folder = staged.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for name in ["ok", "failed", "cancelled"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        staged.keepOnly([folder.appendingPathComponent("failed").path])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(leftovers == ["failed"])
        let cancel = TransferBatch(total: 100)
        await cancel.perform(isCurrent: { true }, name: String.init) { index in
            if index == 2 { cancel.cancel() }
            return success
        }
        precondition(cancel.succeeded == 3 && cancel.remaining == 97 && cancel.failures.isEmpty)
        let unplug = TransferBatch(total: 40)
        var connected = true
        await unplug.perform(isCurrent: { connected }, name: String.init) { index in
            if index == 5 { connected = false }
            return success
        }
        precondition(unplug.processed == 5 && unplug.finished)
        precondition(!batch.complete && !cancel.complete && !unplug.complete)
        print("Session navigation, gallery promises, refresh, partial transfer and safe cancellation PASS")
    }

    @MainActor private static func checkHelp() {
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        var clock = HelpTiming()
        clock.play(at: origin)
        clock.pause(at: origin.addingTimeInterval(HelpTiming.duration / 2))
        let later = origin.addingTimeInterval(120)
        precondition(clock.progress(at: later) == 0.5 && clock.start == nil)
        precondition(HelpTiming.keyPose.progress(at: later) == 0.5)
        clock.play(at: later)
        precondition(clock.progress(at: later.addingTimeInterval(clock.remaining)) == 1)
        let path = (0...100).map { HelpTiming.travel(Double($0) / 100) }
        precondition(path.first == 0 && path[50] == 0.5 && path.last == 1 && path == path.sorted())
        defer { InterfaceSettings.shared.refreshLanguage(["zh-Hans"]) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 830, height: 550),
                             styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let delegate = AppDelegate()
        delegate.window = panel
        let model = delegate.model
        let host = NSHostingView(rootView: WorkspaceView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        var previous: [Page: HelpArticle] = [:]
        for language in ["zh-Hans", "en-GB"] {
            InterfaceSettings.shared.refreshLanguage([language])
            let demos = Page.allCases.flatMap { HelpArticle.content($0).topics.map(\.demo) }
            precondition(demos.count == HelpDemo.allCases.count && Set(demos) == Set(HelpDemo.allCases))
            precondition(Set(Page.allCases.map(HelpArticle.category)).count == Page.allCases.count)
            for page in Page.allCases {
                model.selectPage(page)
                precondition(!model.showingHelp)
                let windows = NSApp.windows.count
                delegate.openGuide()
                delegate.openGuide()
                precondition(model.showingHelp && model.page == page)
                panel.contentView?.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !panel.isKeyWindow)
                precondition(NSApp.windows.count == windows && panel.contentView === host)
                model.selectPage(page)
                precondition(!model.showingHelp && model.page == page)
                let article = HelpArticle.content(page)
                precondition(article.topics.count == 7)
                var carousel = HelpCarousel()
                for index in article.topics.indices {
                    let key = article.topics[index].demo.keyFrame
                    precondition(HelpCarousel.frames.contains(key))
                    for frame in HelpCarousel.frames {
                        precondition(carousel.selection == index && carousel.frame == frame)
                        carousel.hold(index, at: frame)
                        let held = carousel
                        for _ in 0..<40 { carousel.advance(count: article.topics.count) }
                        precondition(carousel == held && carousel.stopped)
                        carousel.resume()
                        carousel.advance(count: article.topics.count)
                    }
                }
                precondition(carousel == HelpCarousel())
                carousel.hold(2, at: 3)
                carousel.hold(1, at: 2)
                precondition(carousel.stopped && carousel.selection == 1 && carousel.frame == 2)
                precondition(Set(article.topics.map(\.label)).count == article.topics.count)
                for step in article.topics {
                    precondition(!step.label.isEmpty && !step.detail.isEmpty)
                    precondition(NSImage(systemSymbolName: step.symbol, accessibilityDescription: nil) != nil)
                }
                if let other = previous[page] {
                    precondition(other.topics.map(\.demo) == article.topics.map(\.demo))
                    precondition(other.topics.map(\.symbol) == article.topics.map(\.symbol))
                    for (a, b) in zip(other.topics, article.topics) {
                        precondition(a.label != b.label && a.detail != b.detail)
                    }
                }
                previous[page] = article
            }
        }
        print("Help topics, localised questions and symbols PASS")
    }

    @MainActor private static func checkUSBFileGuide() throws {
        precondition(USBFileMode.identify([]) == .unknown)
        precondition(USBFileMode.identify(["HDC Interface", "Unrecognised"]) == .unknown)
        precondition(USBFileMode.identify(["HDC Interface"]) == .other)
        precondition(USBFileMode.identify(["PTP", "HDC Interface"]) == .other)
        precondition(USBFileMode.identify(["HDC Interface", "MTP"]) == .fileTransfer)
        let mtp = USBFileMode.withoutHDC(product: "HDC Device", mode: .identify(["MTP"]))
        precondition(mtp == .mtpOnly && mtp.withoutDebug)
        precondition(USBFileMode.withoutHDC(product: "HDC Device", mode: .unknown) == .missingDebug)
        precondition(USBFileMode.withoutHDC(product: "Headset", mode: .unknown) == .unknown)
        precondition(!USBFileMode.fileTransfer.withoutDebug && !USBFileMode.inspectionFailed.withoutDebug)

        let model = DesktopModel()
        model.usbFileMode = .other
        precondition(!model.needsFileTransferGuide)
        var phone = PhoneStatus(session: 1, online: true, supported: true, mirror: "streaming")
        model.receive(try JSONEncoder().encode(phone))
        model.page = .files
        let session = model.cacheID
        precondition(model.needsFileTransferGuide)
        model.usbFileMode = .fileTransfer
        precondition(!model.needsFileTransferGuide)
        precondition(model.page == .files && model.cacheID == session && model.status.inSession)
        model.usbFileMode = .unknown
        precondition(!model.needsFileTransferGuide)
        model.usbFileMode = .other
        precondition(model.needsFileTransferGuide)
        phone.multiple = true
        model.receive(try JSONEncoder().encode(phone))
        precondition(!model.needsFileTransferGuide)
    }

    private static func checkCatMotion() {
        let rest = CatScene.waiting.pose(at: 1)
        precondition(rest.rise > 0.7 && rest.rest == 1)
        precondition(CatScene.catchFile.pose(at: 0, from: rest) == rest)
        for frame in 0...12 {
            let head = CatScene.catchFile.pose(at: Double(frame) / 48, from: rest)
            precondition(head.rise >= rest.rise && head.paws == 1)
        }
        precondition(CatScene.retreat.pose(at: 1, from: rest).rise == 0)
        for frame in 0...48 {
            let unplug = CatScene.unplug.pose(at: Double(frame) / 48)
            precondition(CatScene.reconnect.pose(at: 0, from: unplug) == unplug)
            precondition(CatScene.reconnect.pose(at: 0.6, from: unplug).pull == 0)
        }
        let syncing = CatSignals(online: true, trouble: false, transferring: true, syncing: true,
                                 added: false, dark: false, delivered: nil, complete: false)
        var state = syncing
        state.syncing = false
        precondition(state.action(after: syncing, quickReturn: false, resting: false) == nil)
        state.added = true
        precondition(state.action(after: syncing, quickReturn: false, resting: false) == .photo)
        state.online = false
        state.complete = true
        precondition(state.action(after: syncing, quickReturn: false, resting: true) == .unplug)
        precondition(syncing.action(after: state, quickReturn: true, resting: false) == .reconnect)
        print("Cat handoffs, disconnect priority and real photo additions PASS")
    }

    @MainActor private static func checkBatchChoices(in directory: URL) async throws {
        let duplicate = TransferReceipt(succeeded: 0, total: 1, lastError: "exists", cancelled: false, conflict: true)
        let ok = TransferReceipt(succeeded: 1, total: 1, lastError: "", cancelled: false)
        let batch = TransferBatch(total: 3)
        var attempts = [String]()
        let operation = Task {
            await batch.perform(isCurrent: { true }, name: String.init) { index in
                try await batch.resolve("image.jpg") { target in
                    attempts.append(target ?? "image.jpg")
                    return target == "image 3.jpg" ? ok : duplicate
                }
            }
        }
        while batch.conflict == nil { await Task.yield() }
        batch.choose(.keepBoth, applyAll: true)
        await operation.value
        precondition(batch.complete && attempts.count == 9 && batch.unfinished.isEmpty)
        let skip = TransferBatch(total: 2)
        let skipping = Task {
            await skip.perform(isCurrent: { true }, name: String.init) { _ in
                try await skip.resolve("file") { _ in duplicate }
            }
        }
        while skip.conflict == nil { await Task.yield() }
        skip.choose(.skip, applyAll: true)
        await skipping.value
        precondition(skip.skipped == 2 && skip.succeeded == 0 && skip.failures.isEmpty && skip.unfinished.isEmpty)
        let rename = TransferBatch(total: 1)
        let renaming = Task {
            try await rename.resolve("demo.jpg") { $0 == "chosen.jpg" ? ok : duplicate }
        }
        while rename.conflict == nil { await Task.yield() }
        rename.choose(.named("chosen.jpg"))
        let result = try await renaming.value
        precondition(result.succeeded == 1 && !TransferBatch.validName("../escape") && !TransferBatch.validName("a:b"))
        let meter = TransferBatch(total: 2)
        meter.prepare([100_000, 300_000])
        meter.sample(90_000, now: .now + .seconds(1))
        precondition(meter.fraction == 0.225 && meter.metrics.contains("/s") && meter.metrics.contains("剩余"))
        meter.sample(200_000)
        precondition(meter.currentBytes == 90_000)
        precondition(meter.recoveryPoint == .zero)
        let mixed = TransferBatch(total: 4)
        mixed.prepare([100, 400, 100, 200])
        await mixed.perform(isCurrent: { mixed.processed < 2 }, name: String.init) { index in
            index == 0 ? ok : duplicate
        }
        precondition(mixed.recoveryPoint == TransferCheckpoint(resolved: 1, fraction: 0.125))
        let resumed = TransferBatch(total: 3, checkpoint: mixed.recoveryPoint)
        resumed.prepare([400, 100, 200])
        resumed.sample(200)
        precondition(resumed.fraction == 0.375 && resumed.recoveryPoint == mixed.recoveryPoint)
        let unknown = TransferBatch(total: 2)
        unknown.prepare([-1, 100_000])
        precondition(unknown.totalBytes == nil)
        await unknown.perform(isCurrent: { unknown.processed == 0 }, name: String.init) { _ in ok }
        precondition(unknown.recoveryPoint == TransferCheckpoint(resolved: 1, fraction: 0.5))
        let tree = directory.appendingPathComponent("Transfer")
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        try Data("keep".utf8).write(to: tree.appendingPathComponent("file.txt"))
        try Data("ignore".utf8).write(to: tree.appendingPathComponent(".hidden"))
        let total = await Request(op: "upload", paths: [tree.path]).transferSizes()
        precondition(total == [4])
        let library = directory.appendingPathComponent("Example.photoslibrary")
        let config = LibraryLocation(config: directory.appendingPathComponent("test/settings"))
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        try config.save(library.path)
        precondition(config.read() == library.path)
        let link = directory.appendingPathComponent("link.photoslibrary")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        precondition(!LibraryLocation.available(link.path) && !LibraryLocation.available(directory.path))
        precondition((try? config.save(link.path)) == nil && config.read() == library.path)
        let months = GalleryMonth.index([1_766_500_000,1_766_400_000,1_760_000_000,1_720_000_000].map {
            MediaAsset(album: "test", name: "image", video: false, size: 4, modified: $0)
        })
        precondition(months.map(\.index) == [0,2,3])
        print("Name conflicts, byte progress, library validation and gallery months PASS")
    }

    @MainActor private static func checkReconnect(in directory: URL) async throws {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pipe = Pipe()
        let model = DesktopModel(preferences: defaults, input: pipe.fileHandleForWriting)
        func connect(_ id: Int, _ key: String?) throws {
            var state = PhoneStatus()
            state.online = key != nil
            state.session = id
            state.deviceKey = key
            model.receive(try JSONEncoder().encode(state))
        }
        try connect(1, "test-a")
        let session = model.cacheID
        model.pin("Download/Books", session: session)
        model.pin("Download/Books", session: session)
        model.pin("../unsafe", session: session)
        precondition(model.favorites == ["Download/Books"])
        let files = ["a", "b", "c"].map { PhoneFile(name: $0, directory: false, size: 10) }
        let job = Task { await model.download(files, from: "Download", to: directory) }
        while model.batch?.wireID != 1 { await Task.yield() }
        model.receive(Data(#"{"id":1,"value":{"succeeded":1,"total":1,"lastError":"","cancelled":false}}"#.utf8))
        while model.batch?.wireID != 2 { await Task.yield() }
        model.receive(Data(#"{"progressID":1,"byteCount":8}"#.utf8))
        precondition(model.batch?.currentBytes == 0)
        model.receive(Data(#"{"progressID":2,"byteCount":5}"#.utf8))
        precondition(model.batch?.currentBytes == 5)
        precondition(model.batch?.fraction == 0.5)
        try connect(2, nil)
        await job.value
        let paused = TransferCheckpoint(resolved: 1, fraction: 1.0 / 3)
        precondition(model.pausedCheckpoint == paused)
        try connect(3, "test-b")
        precondition(model.pausedCheckpoint == nil)
        precondition(model.resumable == nil && model.favorites.isEmpty && !model.transferring)
        model.pin("Stale", session: session)
        precondition(model.favorites.isEmpty)
        try connect(4, "test-a")
        precondition(model.favorites == ["Download/Books"])
        guard let plan = model.resumable else { preconditionFailure() }
        precondition(plan.request.paths == ["b", "c"] && plan.request.sizes == [10,10])
        let resume = Task { await model.resume(plan) }
        while model.batch?.wireID != 3 { await Task.yield() }
        precondition(model.batch?.fraction == paused.fraction)
        model.receive(Data(#"{"id":3,"value":{"succeeded":0,"total":1,"lastError":"exists","cancelled":false,"conflict":true}}"#.utf8))
        while model.batch?.conflict == nil { await Task.yield() }
        try connect(5, nil)
        await resume.value
        try connect(6, "test-a")
        precondition(model.resumable?.request.paths == ["b", "c"])
        precondition(model.resumable?.checkpoint == paused)
        model.discard(model.resumable!)
        precondition(model.resumable == nil && !model.transferring)
        print("Interrupted transfer, device isolation, stale events and conflict dismissal PASS")
    }

    private static func checkLauncherIcons() throws {
        let mac = NSBitmapImageRep(cgImage: ScreenMoorMark.image(pixels: 512, surface: .app))
        precondition(mac.colorAt(x: 0, y: 256)!.alphaComponent == 0)
        func checkPhone(_ tile: NSBitmapImageRep) {
            precondition(tile.pixelsWide == 512 && tile.pixelsHigh == 512)
            for x in [0, 511] {
                for y in [0, 511] {
                    precondition(tile.colorAt(x: x, y: y)!.alphaComponent == 1, "Inset phone icon")
                }
            }
        }
        checkPhone(NSBitmapImageRep(cgImage: ScreenMoorMark.image(pixels: 512, surface: .phoneApp)))
        if FileManager.default.fileExists(atPath: "harmony/AppScope/app.json5") {
            for root in ["harmony/AppScope", "harmony/entry/src/main"] {
                let file = URL(fileURLWithPath: root + "/resources/base/media/icon.png")
                checkPhone(NSBitmapImageRep(data: try Data(contentsOf: file))!)
            }
        }
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try checkLauncherIcons()
        InterfaceSettings.shared.refreshLanguage(["zh-Hans"])
        precondition(GalleryImport.destination("全部相册") == "ScreenMoor")
        precondition(GalleryImport.destination("旅行") == "旅行")
        precondition(GalleryImport.types.contains(.png) && !GalleryImport.types.contains(.movie))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let firstImage = try GalleryImport.stage(png, in: directory)
        let secondImage = try GalleryImport.stage(png, in: directory)
        let bytes = try Data(contentsOf: firstImage)
        precondition(firstImage != secondImage && firstImage.pathExtension == "png" && bytes == png)
        precondition((try? GalleryImport.stage(Data("invalid".utf8), in: directory)) == nil)
        checkCatMotion()
        try await checkBatchChoices(in: directory)
        try await checkReconnect(in: directory)
        try await checkTransferQueue(in: directory)
        try await checkGalleryInteractions()
        try await checkFileInteractions()
        try checkDeviceMetrics()
        try checkUSBFileGuide()
        checkHelp()
        let connection = UUID()
        let move = FileMove(session: connection, folder: "Download",
                            files: [PhoneFile(name: "Draft", directory: true, size: 0)])
        precondition(move.allows("Documents", session: connection))
        precondition(move.allows("", session: connection))
        precondition(!move.allows("Download", session: connection))
        precondition(!move.allows("Download/Draft", session: connection))
        precondition(!move.allows("Download/Draft/sub", session: connection))
        precondition(!move.allows("Documents", session: UUID()))
        precondition(DesktopModel.validFileComponent("报告 1.pdf"))
        precondition(!DesktopModel.validFileComponent("../file"))
        let complete = TransferReceipt(succeeded: 3, total: 3, lastError: "", cancelled: false)
        let partial = TransferReceipt(succeeded: 2, total: 3, lastError: "已存在", cancelled: false)
        precondition(complete.outcome(expected: 3) == .complete)
        precondition(complete.outcome(expected: 4) == .failed)
        precondition(partial.outcome(expected: 3) == .partial)
        precondition(TransferReceipt(succeeded: 0, total: 0, lastError: "", cancelled: false).outcome(expected: 0) == .failed)
        precondition(TransferReceipt(succeeded: 3, total: 3, lastError: "", cancelled: true).outcome(expected: 3) == .partial)
        precondition(TransferReceipt(succeeded: 3, total: 3, lastError: "已存在", cancelled: false).outcome(expected: 3) == .partial)
        precondition(TransferReceipt(succeeded: 0, total: 3, lastError: "已存在", cancelled: false).outcome(expected: 3) == .failed)
        precondition(TransferReceipt(succeeded: 4, total: 3, lastError: "", cancelled: false).outcome(expected: 3) == .failed)
        checkGalleryLayout()
        checkAlbumMenu()
        checkGallerySelection()
        try await checkInteractionFlows()
        try await checkGalleryClipboard()
        let pipe = Pipe()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            DesktopModel.readEvents(pipe.fileHandleForReading) { data in
                precondition(data == Data("early".utf8))
                done.signal()
            }
        }
        try pipe.fileHandleForWriting.write(contentsOf: Data("log output\nSM ear".utf8))
        try pipe.fileHandleForWriting.write(contentsOf: Data("ly\n".utf8))
        precondition(done.wait(timeout: .now()+2) == .success, "status must reach SwiftUI before EOF")
        try pipe.fileHandleForWriting.close()
        let m = DesktopModel()
        let result = try JSONDecoder().decode(TransferReceipt.self, from: Data(
            #"{"succeeded":3,"total":3,"lastError":"","cancelled":false}"#.utf8))
        m.showTransferReceipt(result, expected: 3)
        precondition(m.transferOutcome == .complete && m.notice == "已传输 3 项")
        m.notice = "另一个操作"
        precondition(m.transferOutcome == nil)
        m.showTransferReceipt(partial, expected: 3)
        precondition(m.transferOutcome == .partial && m.notice.contains("2/3") && m.notice.contains("已存在"))
        m.notice = ""
        precondition(m.transferOutcome == nil)
        precondition(!m.status.online && m.page == .overview)
        // Page order also determines the existing ⌘1, ⌘2 and ⌘3 menu shortcuts.
        precondition(Page.allCases == [.overview, .gallery, .files, .mirror])
        let albumSummary = GalleryAlbum.grouped([
            MediaAsset(album: "相机", name: "one.heic", video: false, size: 1, modified: 3),
            MediaAsset(album: "相机", name: "two.mp4", video: true, size: 2, modified: 2),
            MediaAsset(album: "截图", name: "screen.png", video: false, size: 3, modified: 1)
        ])
        precondition(Set(albumSummary.map(\.name)) == ["相机", "截图"])
        let camera = albumSummary.first { $0.name == "相机" }
        precondition(camera?.photos == 1 && camera?.videos == 1)
        precondition(camera?.detail == "1 张照片 · 1 个视频")
        precondition(!m.status.canProject)
        let usb = USBEvents()
        var counts: [Int] = []
        precondition(usb.start { counts.append($0) })
        precondition(counts == [USBEvents.probe()])
        usb.rescan()
        precondition(counts.count == 2 && counts.last == USBEvents.probe())
        let watched = WorkspaceLaunch(arguments: ["--background-connect"])
        precondition(!watched.showWorkspace && !watched.deferInitialUSB)
        let quiet = WorkspaceLaunch(arguments: ["--background-update"])
        precondition(!quiet.showWorkspace && quiet.deferInitialUSB)
        let normal = WorkspaceLaunch(arguments: [])
        precondition(normal.showWorkspace && !normal.deferInitialUSB)
        let background = DesktopModel()
        background.start(backgroundUpdate: quiet.deferInitialUSB)
        precondition(background.backgroundUpdatePending && !background.status.online)
        precondition(background.shutdown {} == true)
        var first = PhoneStatus(session: 1,model: "Test phone",online: true,supported: true,waiting: true)
        first.details = .init(brand: "HUAWEI", modelNumber: "DEMO-01", system: "HarmonyOS", osVersion: "6.0")
        m.receive(try JSONEncoder().encode(first))
        precondition(m.status.projection == "正在检查手机状态…" && m.status.canProject)
        precondition(m.waitingForOverview && !m.updatingOverview && m.status.details != nil)
        m.workspaceVisible = false
        await m.refreshMetrics()
        precondition(m.waitingForOverview)
        m.workspaceVisible = true
        await m.refreshMetrics() // No bridge in this test. A failed read must end the wait.
        precondition(!m.waitingForOverview && m.metrics == nil && m.status.details != nil)
        for (reason, title) in [("PROTECTED", "当前页面受保护"), ("UNKNOWN", "无法识别前台应用"), ("LOCKED", "手机已锁定")] {
            first.mirrorBlock = reason
            m.receive(try JSONEncoder().encode(first))
            precondition(m.status.projection == title && m.notice.isEmpty)
        }
        first.mirrorBlock = nil
        precondition(m.status.details == first.details && m.page == .overview)
        var scan = first
        scan.syncing = true
        scan.photos = "正在核对 Apple 照片 · 1 / 3"
        m.receive(try JSONEncoder().encode(scan))
        precondition(m.backgroundActivity == scan.photos)
        m.preparingPhotos = "正在读取图片 1/2"
        precondition(m.backgroundActivity == m.preparingPhotos)
        m.preparingPhotos = nil
        m.receive(try JSONEncoder().encode(first))
        precondition(m.backgroundActivity == nil)
        let lastID = m.cacheID
        m.page = .gallery
        var live = first
        live.waiting = false
        live.mirror = "protected"
        m.receive(try JSONEncoder().encode(live))
        precondition(m.status.inSession && m.status.projection == "当前页面受保护")
        live.mirror = "streaming"
        live.checked = "11:23:54"
        m.receive(try JSONEncoder().encode(live))
        precondition(m.status.inSession && m.status.projection == "投屏中" && m.status.checked == live.checked)
        precondition(m.page == .gallery && m.cacheID == lastID)
        m.receive(Data(#"{"notice":"已完成"}"#.utf8))
        precondition(m.notice == "已完成")
        m.receive(Data("unexpected data".utf8))
        precondition(m.status == live)
        m.page = .mirror
        live.mirror = "stopping"
        m.receive(try JSONEncoder().encode(live))
        precondition(m.page == .mirror && !m.status.canProject && !m.status.inSession)
        m.page = .gallery
        precondition(m.status.galleryRefreshHint == "刷新手机图库")
        precondition(m.status.galleryImportHint.contains("Apple 照片"))
        live.syncing = true
        live.photos = "正在检查手机图库"
        m.receive(try JSONEncoder().encode(live))
        precondition(m.page == .gallery && m.status.syncing && m.status.details == first.details)
        precondition(m.status.galleryRefreshHint == "刷新手机图库")
        precondition(m.status.galleryImportHint.contains(live.photos) && m.status.galleryImportHint.contains(live.checked))
        m.attachment(0)
        precondition(m.status.details == nil && !m.status.syncing && m.status.galleryRefreshHint == "刷新")
        precondition(!m.status.online && !m.status.inSession && m.status.checked.isEmpty)
        precondition(m.cacheID != lastID && m.page == .overview && m.notice.isEmpty)
        var again = first
        again.session = 2
        m.receive(try JSONEncoder().encode(again))
        precondition(m.status == again && !m.status.inSession && m.waitingForOverview)
        let artwork = ScreenMoorMark.image(pixels: 512, surface: .app)
        let encoded = NSBitmapImageRep(cgImage: artwork).representation(using: .png, properties: [:])!
        let sample = directory.appendingPathComponent("screenmoor-preview.png")
        try encoded.write(to: sample)
        let image = try DesktopModel.thumbnail(sample, edge: 41)
        precondition(max(image.width,image.height) <= 41)
        try checkFileListing()
        try await checkFileActions(in: directory)
        try await checkScratch(in: directory)
        try await checkCacheBounds()
        try await PhoneStreamTest.run()
        try await checkDocumentCache()
        try await checkBrowserIndex()
        let clip = MediaAsset(album: "Camera", name: "clip.mp4", video: true, size: 21_600_000, modified: 1)
        precondition(clip.canPreview)
        precondition(!MediaAsset(album: "Camera", name: "large.mov", video: true,
                                 size: 64 * 1024 * 1024 + 1, modified: 1).canPreview)
        if let path = ProcessInfo.processInfo.environment["SCREENMOOR_TEST_VIDEO"] {
            let file = try FilePreview(PhoneFile(name: clip.name, directory: false, size: clip.size))
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file.url)
            let frame = try await DesktopModel.poster(file, edge: 256)
            precondition(frame.width > 0 && frame.height > 0 && max(frame.width, frame.height) <= 256)
            print("Video poster PASS", frame.width, frame.height)
        }
        await checkPreviews()
        try await checkMoviePaging()
        try await checkImportedPreviews(encoded)
        precondition(m.shutdown {} == true)
        print("ScreenMoor desktop, USB attachment, session isolation and ImageIO: PASS")
    }

    @MainActor private static func checkDocumentCache() async throws {
        let cache = DocumentCache()
        let file = PhoneFile(name: "report.txt", directory: false, size: 3)
        var reads = 0, probes = 0
        var stamp = "one"
        @MainActor func read(_ folder: String = "A") async throws -> FilePreview {
            try await cache.read(file, in: folder) {
                probes += 1
                return stamp
            } fetch: { url in
                reads += 1
                try await Task.sleep(for: .milliseconds(5))
                try Data(stamp.utf8).write(to: url)
                return stamp
            }
        }
        let a = Task { try await read() }
        let b = Task { try await read() }
        let (first, second) = try await (a.value, b.value)
        precondition(first === second && reads == 1 && probes == 0)
        let hit = try await read()
        precondition(hit === first && reads == 1 && probes == 1)
        stamp = "two"
        let changed = try await read()
        precondition(changed !== first && reads == 2)
        try FileManager.default.removeItem(at: changed.url)
        _ = try await read()
        _ = try await read("B")
        precondition(reads == 4)
        cache.clear()
        _ = try await read()
        precondition(reads == 5)
        print("Document cache coalescing, validation, folder and session isolation PASS")
    }

    @MainActor private static func checkBrowserIndex() async throws {
        let model = DesktopModel()
        let index = model.folderIndex
        let folder = PhoneFile(name: "Download", directory: true, size: 0)
        var reads = 0
        let load: @MainActor () async throws -> [PhoneFile] = { reads += 1; return [folder] }
        async let a = index.read("", load: load)
        async let b = index.read("", load: load)
        let pair = try await (a, b)
        precondition(pair.0 == [folder] && pair.1 == [folder] && reads == 1)
        _ = try await index.read("Download") { [] }
        precondition(index.cached("Download") == [])
        for _ in 0..<100 {
            _ = try await index.read("", load: load)
            _ = try await index.read("Download", load: load)
        }
        precondition(reads == 1)
        let later = ContinuousClock.now.advanced(by: .seconds(9))
        precondition(index.cached("", now: later) == [folder])
        precondition(index.cached("", now: later.advanced(by: .seconds(60))) == nil)
        _ = try await index.read("", now: later, load: load)
        precondition(reads == 2)
        index.clear()
        _ = try await index.read("", load: load)
        precondition(reads == 3)
        let pending = Task { try await index.read("old") { () async throws -> [PhoneFile] in
            index.clear()
            return [folder]
        } }
        do { _ = try await pending.value; preconditionFailure("invalidated listing returned") }
        catch is CancellationError {}
        precondition(index.cached("old") == nil)
        for i in 0..<33 { _ = try await index.read(String(i)) { [] } }
        precondition(index.cached("0") == nil && index.cached("32") == [])
        model.attachment(0)
        precondition(index.cached("32") == nil)
        print("Folder index: 100 round trips with zero extra loads, expiry and invalidation PASS")
    }

    private actor SampleAlbum: ImportedPreviewSource {
        let bytes: Data
        private(set) var lookups = 0
        init(_ bytes: Data) { self.bytes = bytes }
        func thumbnail(_ item: MediaAsset, edge: Int) async -> NSImage? {
            lookups += 1
            return ImportedPreviews.verifiedThumbnail(bytes, digest: item.receipt ?? "", edge: edge)
        }
    }

    @MainActor private static func checkImportedPreviews(_ data: Data) async throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let model = DesktopModel()
        let album = SampleAlbum(data)
        model.importedPreviews = album
        var photo = MediaAsset(album: "Camera", name: "sample.png", video: false, size: Int64(data.count),
                               modified: 42, receipt: digest)
        // With no USB pipe, only a verified local tile can succeed. Detail,
        // missing receipts and incorrect matches must take the USB route.
        let tile = try await model.preview(photo, edge: PreviewStore.tileEdge)
        precondition(max(tile.size.width, tile.size.height) <= CGFloat(PreviewStore.tileEdge))
        let detail = try? await model.preview(photo, edge: PreviewStore.detailEdge)
        photo.receipt = nil
        let missing = try? await model.preview(photo, edge: PreviewStore.tileEdge)
        let requests = await album.lookups
        precondition(detail == nil && missing == nil && requests == 1)
        photo.receipt = String(repeating: "0", count: 64)
        let wrong = try? await model.preview(photo, edge: PreviewStore.tileEdge)
        let attempts = await album.lookups
        precondition(wrong == nil && attempts == 2)
        model.attachment(0)
        precondition(model.importedPreviews is ImportedPreviews)
        print("Local tile, full preview over USB, mismatch fallback and disconnect PASS")
    }

    @MainActor private static func checkMoviePaging() async throws {
        let model = DesktopModel()
        var active = 0, peak = 0, reads = 0
        let clips = (0..<8).map { MediaAsset(album: "A", name: "clip\($0).mp4", video: true, size: 1, modified: 1) }
        let jobs = (clips + [clips[0]]).map { clip in
            Task {
                try await model.movie(clip) { _ in
                    active += 1
                    reads += 1
                    peak = max(active, peak)
                    defer { active -= 1 }
                    try await Task.sleep(for: .milliseconds(15))
                }
            }
        }
        for job in jobs { _ = try await job.value }
        precondition(peak == 4 && active == 0 && reads == clips.count)
        print("Video paging under load and shared preview reads PASS")
    }

    @MainActor private static func checkPreviews() async {
        let items = (0..<6).map { MediaAsset(album: "Test", name: "\($0).jpg", video: false, size: 1, modified: 1) }
        var starts: [MediaAsset] = []
        var blocked: [CheckedContinuation<Void, Never>] = []
        let sample = NSImage(size: NSSize(width: 10, height: 10))
        let store = PreviewStore { item, _ in
            starts.append(item)
            if starts.count <= 3 { await withCheckedContinuation { blocked.append($0) } }
            return sample
        }
        let jobs = items.prefix(3).map { item in Task { await store.image(for: item, edge: PreviewStore.tileEdge) } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while blocked.count < 3 {
            precondition(ContinuousClock.now < deadline, "preview workers did not start")
            await Task.yield()
        }
        let duplicate = Task { await store.image(for: items[0], edge: PreviewStore.tileEdge) }
        let obsolete = Task { await store.image(for: items[3], edge: PreviewStore.tileEdge) }
        let tile = Task { await store.image(for: items[4], edge: PreviewStore.tileEdge) }
        let detail = Task { await store.image(for: items[5], edge: PreviewStore.detailEdge) }
        while store.queuedCount < 3 {
            precondition(ContinuousClock.now < deadline, "preview requests did not queue")
            await Task.yield()
        }
        obsolete.cancel()
        let discarded = await obsolete.value
        precondition(discarded == nil && starts.count == 3 && store.queuedCount == 2)
        blocked.removeFirst().resume()
        _ = await detail.value
        _ = await tile.value
        for waiter in blocked { waiter.resume() }
        for job in jobs { _ = await job.value }
        let shared = await duplicate.value
        precondition(shared === sample && store.tile(for: items[0]) === sample)
        _ = await store.image(for: items[0], edge: PreviewStore.tileEdge)
        precondition(starts.count == 5 && starts.suffix(2) == [items[5], items[4]])
        print("Preview concurrency, cancellation, detail priority and reuse PASS")
    }

    @MainActor private static func checkCacheBounds() async throws {
        let cache = DocumentCache()
        var paths = [URL]()
        func retained() -> Int { paths.filter { FileManager.default.fileExists(atPath: $0.path) }.count }
        for (count, size, limit) in [(100, 1, 24), (5, 64 * 1024 * 1024, 2)] {
            for i in 0..<count {
                let file = PhoneFile(name: "test-\(i).pdf", directory: false, size: Int64(size))
                _ = try await cache.read(file, in: "", version: { "v1" }) { url in
                    // Sparse files exercise the byte limit without writing large originals.
                    try Data().write(to: url)
                    let handle = try FileHandle(forWritingTo: url)
                    try handle.truncate(atOffset: UInt64(size))
                    try handle.close()
                    paths.append(url)
                    return "v1"
                }
            }
            precondition(retained() == limit)
            cache.clear()
            precondition(retained() == 0)
        }
        print("100 small previews retained 24, five 64 MiB previews retained two, clear retained zero PASS")
    }

    @MainActor private static func checkScratch(in root: URL) async throws {
        let fm = FileManager.default
        try Scratch.checkSpace(1, available: 1_073_741_825)
        precondition((try? Scratch.checkSpace(2, available: 1_073_741_825)) == nil)
        precondition((try? Scratch.checkSpace(.max, available: .max)) == nil)
        let dead = pid_t.max
        let work = Scratch.location(root: root, pid: dead)
        let live = Scratch.location(root: root)
        let paste = Scratch.location(clipboard: true, root: root, pid: dead)
        let legacy = root.appendingPathComponent("ScreenMoor-" + UUID().uuidString)
        let link = Scratch.location(root: root, pid: dead)
        for entry in [work, live, paste, legacy] {
            try fm.createDirectory(at: entry, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: legacy)
        try Data().write(to: paste.appendingPathComponent(".board-42"))
        let later = Date().addingTimeInterval(4000)
        Scratch.reap(in: root, clipboard: 42, now: later)
        precondition(!fm.fileExists(atPath: work.path))
        precondition([live, paste, legacy, link].allSatisfy { fm.fileExists(atPath: $0.path) })
        Scratch.reap(in: root, clipboard: 43)
        precondition(fm.fileExists(atPath: paste.path))
        Scratch.reap(in: root, clipboard: 43, now: later)
        precondition(!fm.fileExists(atPath: paste.path))
        Scratch.reap(in: root, exiting: true, clipboard: 43)
        precondition(!fm.fileExists(atPath: live.path))
        let asset = MediaAsset(album: "Test", name: "sample.mp4", video: true, size: 3, modified: 1)
        let promise = PhoneFilePromise(PhoneFile(name: asset.name, directory: false, size: asset.size)) {
            try Data([1, 2, 3]).write(to: $0)
        }
        let provider = promise.provider()
        let url = root.appendingPathComponent(asset.name)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            promise.filePromiseProvider(provider, writePromiseTo: url) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        let bytes = try Data(contentsOf: url)
        precondition(bytes == Data([1, 2, 3]))
        print("Scratch recovery, active and clipboard protection, file-backed drag PASS")
    }

    @MainActor private static func checkFileActions(in directory: URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = PhoneFile(name: "Documents", directory: true, size: 0)
        let pdf = PhoneFile(name: "Notes.PDF", directory: false, size: 42)
        precondition(pdf.canOpenOnMac && !folder.canOpenOnMac)
        precondition(!PhoneFile(name: "Notes.pdf.command", directory: false, size: 1).canOpenOnMac)
        let first = pdf.openDestination(in: directory)
        try Data([1]).write(to: first)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        precondition(board.writeObjects([directory as NSURL, first as NSURL]))
        precondition(BrowserTable.fileURLs(board)?.map(\.path) == [directory.path, first.path])
        precondition(pdf.openDestination(in: directory).lastPathComponent == "Notes 2.PDF")

        let narrowed = FileRowChanges(from: [folder, pdf], to: [pdf])
        precondition(narrowed?.removed == IndexSet(integer: 0) && narrowed?.inserted.isEmpty == true)
        precondition(FileRowChanges(from: [pdf], to: [folder, pdf])?.inserted == IndexSet(integer: 0))
        precondition(FileRowChanges(from: [folder, pdf], to: [pdf, folder]) == nil)
        precondition(FileRowChanges(from: [pdf, pdf], to: [pdf]) == nil)
        let large = (0...80).map { PhoneFile(name: "\($0)", directory: false, size: 10) }
        precondition(FileRowChanges(from: large, to: []) == nil)
        var opened: [PhoneFile] = [], previews: [PhoneFile] = []
        var presented: WorkspaceMenu?
        let page = FileTable(files: [pdf, folder], selection: .constant([]), location: "",
                             activate: { opened.append($0) }, save: { _ in }, receive: { _, _ in },
                             send: { file, url in
                                 if file.directory {
                                     try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                                     try Data([2]).write(to: url.appendingPathComponent("child"))
                                 } else { try Data([1]).write(to: url) }
                             }, cancel: {}, up: {}, session: UUID(), folder: "",
                             edit: { _ in }, newFolder: {}, quickLook: { previews.append($0) },
                             showMenu: { presented = $0 }, queueReady: true)
        let table = BrowserTable(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
        table.addTableColumn(NSTableColumn(identifier: .init(FileColumn.name.rawValue)))
        table.allowsMultipleSelection = true
        table.dataSource = table
        table.delegate = table
        table.update(page)
        func event(_ row: Int, double: Bool = false) -> NSEvent {
            let point = NSPoint(x: 20, y: row >= table.numberOfRows ? 200 : table.rect(ofRow: row).midY)
            return NSEvent.mouseEvent(with: double ? .leftMouseDown : .rightMouseDown,
                location: table.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: double ? 2 : 1, pressure: 1)!
        }
        var busy = page
        busy.busy = true
        busy.queueReady = false
        table.update(busy)
        table.rightMouseDown(with: event(1))
        precondition(presented?.items.map(\.title) == ["快速查看"])
        precondition(table.tableView(table, pasteboardWriterForRow: 1) == nil)
        table.update(page)
        table.rightMouseDown(with: event(1))
        let menu = presented!
        precondition(menu.point?.x == 20 && menu.items.allSatisfy { $0.icon != nil })
        precondition(menu.pinnedCount == 6 && menu.items.last?.destructive == true)
        precondition(menu.items.map(\.title) == ["存到下载并打开", "快速查看", "存到 Mac…", "重命名", "剪切", "新建文件夹…", "从手机删除…"])
        precondition(table.selectedRow == 1 && menu.items.prefix(2).map(\.title) == ["存到下载并打开", "快速查看"])
        menu.items[0].perform()
        menu.items[1].perform()
        precondition(opened == [pdf] && previews == [pdf])
        table.mouseDown(with: event(0, double: true))
        menu.items[0].perform()
        table.mouseDown(with: event(1, double: true))
        precondition(opened == [pdf, folder] && previews == [pdf, pdf])
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        table.rightMouseDown(with: event(0))
        precondition(table.numberOfSelectedRows == 2 && presented?.items.map(\.title) == ["剪切", "新建文件夹…"])
        table.rightMouseDown(with: event(8))
        precondition(table.numberOfSelectedRows == 0 && presented?.items.map(\.title) == ["新建文件夹…"])
        table.fileBoard = board
        func shortcut(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            table.handleClipboard(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: key == "c" ? 8 : 9)!)
        }
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        precondition(!shortcut("c", .control) && shortcut("c"))
        await table.finderCopy?.value
        precondition(board.pasteboardItems?.allSatisfy { $0.types.contains(.fileURL) } == true)
        let urls = BrowserTable.fileURLs(board)!
        precondition(urls.map(\.lastPathComponent) == [folder.name, pdf.name])
        defer { try? FileManager.default.removeItem(at: urls[0].deletingLastPathComponent()) }
        let paste = directory.appendingPathComponent("Paste")
        try FileManager.default.createDirectory(at: paste, withIntermediateDirectories: false)
        for url in urls { try FileManager.default.copyItem(at: url, to: paste.appendingPathComponent(url.lastPathComponent)) }
        let nested = try Data(contentsOf: paste.appendingPathComponent("Documents/child"))
        let copied = try Data(contentsOf: paste.appendingPathComponent("Notes.PDF"))
        precondition(nested == Data([2]) && copied == Data([1]))
        var edits: [FileEdit] = []
        var received: [URL] = []
        table.update(FileTable(files: [], selection: .constant([]), location: "Archive",
            activate: { _ in }, save: { _ in }, receive: { urls, _ in received = urls },
            send: { _, _ in }, cancel: {}, up: {}, session: page.session, folder: "Archive",
            edit: { edits.append($0) }, newFolder: {}, quickLook: { _ in }, showMenu: { _ in }, queueReady: true))
        precondition(shortcut("v") && shortcut("v", [.command, .option]) && shortcut("v"))
        precondition(edits.count == 2)
        guard case .copy(let copies, "", "Archive") = edits[0],
              case .move(let moves, "", "Archive") = edits[1] else { preconditionFailure() }
        precondition(copies == [folder, pdf] && moves == copies)
        board.clearContents()
        precondition(board.writeObjects([first as NSURL]) && shortcut("v") && received == [first])
        presented = nil
        table.isEnabled = false
        table.rightMouseDown(with: event(1))
        precondition(presented == nil)
        print("File context menu, double-click, Quick Look and local copy naming PASS")
    }

    private static func checkFileListing() throws {
        let folder = PhoneFile(name: "Documents", directory: true, size: 0)
        let pdf = PhoneFile(name: "Document 2.PDF", directory: false, size: 42)
        let note = PhoneFile(name: "旅行笔记.txt", directory: false, size: 10)
        let entries = [folder, pdf, note]
        let all = FileListing(entries, matching: " ")
        precondition(all.count == 3 && all.folders == [folder] && all.files == [pdf, note])
        precondition(all.downloadable([folder.id, pdf.id]).isEmpty)
        precondition(all.downloadable([note.id, pdf.id]) == [pdf, note])
        let filtered = FileListing(entries, matching: "  pdf ")
        precondition(filtered.count == 1 && filtered.downloadable([pdf.id]) == [pdf])
        precondition(filtered.downloadable([pdf.id, note.id]).isEmpty)
        precondition(FileListing(entries, matching: "doc").count == 2)
        precondition(FileListing(entries, matching: "旅行").files == [note])
        precondition(FileListing(entries, matching: "missing").count == 0)

        let later = PhoneFile(name: "Document 10.PDF", directory: false, size: 1)
        precondition(FileColumn.name.sorted([later, pdf, folder], ascending: true) == [folder, pdf, later])
        precondition(FileColumn.size.sorted([later, pdf, folder], ascending: false) == [folder, pdf, later])
        precondition(FileColumn.size.sorted(entries, ascending: true) == [folder, note, pdf])
        var history = FileHistory()
        history.current.query = "doc"
        history.current.selection = [folder.id]
        history.open(history.current.child(folder.name))
        precondition(history.current.folder == "Documents" && history.current.query.isEmpty)
        history.open(history.current.child("Reports"))
        precondition(history.current.folder == "Documents/Reports")
        history.back()
        history.back()
        precondition(history.current.query == "doc" && history.current.selection == [folder.id])
        history.forward()
        history.open("")
        precondition(history.next.isEmpty && history.current.selection == [folder.id])
        history.back()
        precondition(history.current.folder == "Documents")

        precondition((try? FilePreview(folder)) == nil)
        precondition((try? FilePreview(PhoneFile(name: "large", directory: false, size: 67_108_865))) == nil)
        let temporary: URL
        do {
            let copy = try FilePreview(pdf)
            temporary = copy.url.deletingLastPathComponent()
            let attributes = try FileManager.default.attributesOfItem(atPath: temporary.path)
            precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
            precondition(temporary.deletingLastPathComponent().standardizedFileURL ==
                         FileManager.default.temporaryDirectory.standardizedFileURL)
            try Data("preview".utf8).write(to: copy.url)
        }
        precondition(!FileManager.default.fileExists(atPath: temporary.path))
    }
}
