import AppKit
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
import SwiftUI
import QuickLook

struct MediaAsset: Codable, Hashable, Identifiable {
    let album: String
    let name: String
    let video: Bool
    let size: Int64
    let modified: Int64

    var date: Date { Date(timeIntervalSince1970: TimeInterval(modified)) }
    var canPreview: Bool { !video && size <= 64 * 1024 * 1024 }
    var id: String { "\(album)\u{0}\(name)\u{0}\(modified)\u{0}\(size)" }
}

struct PhoneFile: Codable, Hashable, Identifiable {
    let name: String
    let directory: Bool
    let size: Int64

    var id: String { name }
}

private func formattedSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func chosenFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "选择"
    return panel.runModal() == .OK ? panel.url : nil
}

private func chosenFiles() -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.prompt = "发送"
    return panel.runModal() == .OK ? panel.urls : []
}

private actor PreviewGate {
    static let shared = PreviewGate()
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if active < 3 { active += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().resume() }
    }
}

@MainActor private final class PreviewStore {
    static let shared = PreviewStore()
    private let cache = NSCache<NSString, NSImage>()
    private init() { cache.countLimit = 48; cache.totalCostLimit = 48 * 1024 * 1024 }
    func image(for asset: MediaAsset, edge: Int, using model: DesktopModel) async -> NSImage? {
        let key = "\(model.cacheID)/\(asset.id)/\(edge)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        await PreviewGate.shared.acquire()
        defer { Task { await PreviewGate.shared.release() } }
        if Task.isCancelled { return nil }
        do {
            let image = try await model.preview(asset, edge: edge)
            if !Task.isCancelled { cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
            return Task.isCancelled ? nil : image
        } catch { return nil }
    }
}

// The phone index has no dimensions. Reserve a square slot until ImageIO
// returns the oriented thumbnail, then place each item in the shortest column.
struct GalleryLayout {
    let columns: Int
    private static let maxRatio: CGFloat = 2.25
    let frames: [CGRect]
    let height: CGFloat

    init(width: CGFloat, count: Int, ratios: [Int: CGFloat], zoom: Int = 0) {
        let gap: CGFloat = 4
        columns = max(1, Int((width + gap) / (160 + gap)) - zoom)
        let tileWidth = max(1, (width + gap) / CGFloat(columns) - gap)
        var bottoms = Array(repeating: CGFloat.zero, count: columns)
        var result: [CGRect] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] }!
            // Keep panoramas and long screenshots usable in the grid.
            let ratio = min(Self.maxRatio, max(0.5, ratios[index] ?? 1))
            let frame = CGRect(x: CGFloat(column) * (tileWidth + gap), y: bottoms[column],
                               width: tileWidth, height: (tileWidth * ratio).rounded())
            result.append(frame)
            bottoms[column] = frame.maxY + gap
        }
        frames = result
        height = max(0, bottoms.max()! - gap)
    }

    // Only nearby tiles may request originals over USB. Origins are ordered by
    // height, so a jump down a large library can skip all preceding rows.
    func visibleIndices(in range: ClosedRange<CGFloat>) -> [Int] {
        guard let first = frames.first else { return [] }
        let earliest = range.lowerBound - (first.width * Self.maxRatio).rounded()
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].minY < earliest { low = mid + 1 } else { high = mid }
        }
        return frames.indices.dropFirst(low).prefix { frames[$0].minY <= range.upperBound }
            .filter { frames[$0].maxY >= range.lowerBound }
    }
}

// The indices belong to the currently filtered, date-ordered list. Changing
// the album, filter or device always creates a new selection.
struct GallerySelection {
    private(set) var indices = IndexSet()
    private(set) var current: Int?
    private var anchor: Int?

    mutating func select(_ index: Int, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.shift), let anchor {
            if !modifiers.contains(.command) { indices.removeAll() }
            indices.insert(integersIn: min(anchor, index)...max(anchor, index))
        } else if modifiers.contains(.command) && indices.contains(index) {
            indices.remove(index)
            current = indices.last
            anchor = current
            return
        } else {
            if !modifiers.contains(.command) { indices.removeAll() }
            indices.insert(index)
            anchor = index
        }
        current = index
    }

    mutating func selectAll(count: Int) {
        indices = IndexSet(integersIn: 0..<count)
        current = indices.first
        anchor = current
    }

    mutating func move(_ direction: Int, count: Int, extend: Bool = false) {
        let next = current.map { $0 + direction } ?? 0
        guard (0..<count).contains(next) else { return }
        select(next, modifiers: extend ? .shift : [])
    }
}

private struct GalleryWaterfall: View {
    let model: DesktopModel
    let assets: [MediaAsset]
    let zoom: Int
    let selection: GallerySelection
    let reveal: Int?
    let click: (Int, NSEvent.ModifierFlags, Int) -> Void
    let deselect: () -> Void
    @State private var ratios: [Int: CGFloat] = [:]

    var body: some View {
        GeometryReader { bounds in
            let layout = GalleryLayout(width: bounds.size.width, count: assets.count, ratios: ratios, zoom: zoom)
            GalleryViewport(layout: layout, height: bounds.size.height, cursor: reveal, deselect: deselect) { index in
                GalleryTile(model: model, asset: assets[index], selected: selection.indices.contains(index),
                            click: { click(index, $0, $1) }, measured: { size in
                    guard size.width > 0, size.height > 0 else { return }
                    let ratio = size.height / size.width
                    if ratios[index] != ratio { ratios[index] = ratio }
                })
            }
        }
    }
}

// Isolate the scroll offset so scrolling alone never rebuilds the layout.
private struct GalleryViewport<Tile: View>: View {
    private struct Position: Equatable {
        let columns: Int
        let offset: CGFloat
        let contentHeight: CGFloat
        let atEnd: Bool
    }

    let layout: GalleryLayout
    let height: CGFloat
    let cursor: Int?
    let deselect: () -> Void
    let tile: (Int) -> Tile
    @State private var firstVisible = 0
    @State private var offset: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()

    var body: some View {
        let nearby = (offset - 120)...(offset + height + 180)
        ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(height: max(layout.height, height - 24))
                    .contentShape(Rectangle()).onTapGesture(perform: deselect)
                ForEach(layout.visibleIndices(in: nearby), id: \.self) { index in
                    let frame = layout.frames[index]
                    tile(index)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: cursor) { _, index in
            guard let index, layout.frames.indices.contains(index) else { return }
            let frame = layout.frames[index]
            if frame.minY < offset || frame.maxY > offset + height {
                scrollPosition.scrollTo(y: max(0, frame.midY - height / 2))
            }
        }
        .onScrollGeometryChange(for: Position.self) { geometry in
            let rect = geometry.visibleRect
            return Position(columns: layout.columns, offset: (max(0, rect.minY) / 60).rounded(.down) * 60,
                            contentHeight: geometry.contentSize.height,
                            atEnd: rect.minY > 0 && rect.maxY >= geometry.contentSize.height - 1)
        } action: { previous, current in
            offset = current.offset
            // Resize around the old leading asset before recording the new viewport.
            if previous.atEnd && current.contentHeight > previous.contentHeight {
                scrollPosition.scrollTo(edge: .bottom)
            } else if previous.columns != current.columns, firstVisible > 0, layout.frames.indices.contains(firstVisible) {
                scrollPosition.scrollTo(y: layout.frames[firstVisible].minY)
            }
            firstVisible = layout.visibleIndices(in: current.offset...(current.offset + height)).first ?? 0
        }
    }
}

// Read the actual mouse-down event, so a single click selects immediately
// without waiting out the system's double-click interval.
private struct GalleryClick: NSViewRepresentable {
    let click: (NSEvent.ModifierFlags, Int) -> Void

    final class HitArea: NSView {
        var click: ((NSEvent.ModifierFlags, Int) -> Void)?
        override func mouseDown(with event: NSEvent) { click?(event.modifierFlags, event.clickCount) }
    }
    func makeNSView(context: Context) -> HitArea { HitArea() }
    func updateNSView(_ view: HitArea, context: Context) { view.click = click }
}

private struct GalleryTile: View {
    let model: DesktopModel
    let asset: MediaAsset
    let selected: Bool
    let click: (NSEvent.ModifierFlags, Int) -> Void
    let measured: (CGSize) -> Void
    @State private var image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        ZStack {
            Color.primary.opacity(0.055)
            if let image {
                GeometryReader { rect in
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: rect.size.width, height: rect.size.height).clipped()
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: asset.video ? "video" : "photo")
                        .font(.system(size: 24, weight: .light))
                    if !asset.canPreview { Text(formattedSize(asset.size)).font(.caption) }
                }.foregroundStyle(.secondary)
            }
        }
        .clipShape(shape)
        .overlay {
            if selected {
                shape.strokeBorder(.white, lineWidth: 4)
                shape.strokeBorder(Color.accentColor, lineWidth: 3)
            }
            GalleryClick(click: click)
        }
        .help("\(asset.album) / \(asset.name) · \(asset.date.formatted(date: .long, time: .omitted)) · \(formattedSize(asset.size))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.name)
        .accessibilityValue(Text(asset.date, style: .date))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { click([], 1) }
        .accessibilityAction(named: "打开") { click([], 2) }
        .task(id: asset.id) {
            guard asset.canPreview, let preview = await PreviewStore.shared.image(for: asset, edge: 640, using: model),
                  !Task.isCancelled else { return }
            image = preview
            measured(preview.size)
        }
    }
}

enum GalleryImport {
    static let extensions = ["png", "jpeg", "jpg", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff", "dng", "avif"]
    static let types = extensions.compactMap { UTType(filenameExtension: $0) }

    static func destination(_ album: String) -> String {
        album == "全部相册" ? "ScreenMoor" : album
    }

    // PhotosPicker supplies bytes without a dependable filename. Keep the selected encoding.
    static func stage(_ data: Data, in directory: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source),
              let suffix = UTType(type as String)?.preferredFilenameExtension,
              extensions.contains(suffix) else { throw DesktopError("不支持所选图片格式") }
        let url = directory.appendingPathComponent("IMG_" + UUID().uuidString).appendingPathExtension(suffix)
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }
}

struct GalleryPage: View {
    @ObservedObject var model: DesktopModel
    let refreshID: UUID
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var assets: [MediaAsset] = []
    @State private var selection = GallerySelection()
    @State private var album = "全部相册"
    @State private var kind = "全部类型"
    @State private var galleryID = UUID()
    @State private var loading = true
    @State private var error: String?
    @State private var previewing = false
    @State private var reveal: Int?
    @State private var zoom = 0.0
    @State private var compact = false
    @State private var showingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var photoTarget: (session: UUID, album: String)?
    @State private var preparing = false

    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var filtered: [MediaAsset] {
        assets.filter { (album == "全部相册" || $0.album == album) &&
            (kind == "全部类型" || ($0.video ? "视频" : "照片") == kind) }
    }
    private var albums: [String] { ["全部相册"] + Set(assets.map(\.album)).sorted() }

    private var albumMenu: some View {
        Menu {
            Picker("相册", selection: $album) {
                ForEach(albums, id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(album).font(.system(size: 24, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.muted)
            }.frame(height: 34)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(HoverRow())
        .accessibilityLabel("相册").accessibilityValue(album).help(album)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button { zoom -= 1 } label: {
                Label("缩小缩略图", systemImage: "minus").frame(width: 24, height: 28)
            }.disabled(zoom <= -3).help("缩小缩略图")
            if !compact {
                Slider(value: $zoom, in: -3...2, step: 1) { Text("缩略图大小") }
                    .labelsHidden().controlSize(.small).frame(width: 78)
            }
            Button { zoom += 1 } label: {
                Label("放大缩略图", systemImage: "plus").frame(width: 24, height: 28)
            }.disabled(zoom >= 2).help("放大缩略图")
        }
        .buttonStyle(HoverRow()).labelStyle(.iconOnly).foregroundStyle(ink.muted).fixedSize()
    }

    private var importMenu: some View {
        let target = GalleryImport.destination(album)
        return Menu {
            Button {
                photoTarget = (model.cacheID, target)
                showingPhotos = true
            } label: { Label("从照片图库选取…", systemImage: "photo.on.rectangle") }
            Button {
                let session = model.cacheID
                let panel = NSOpenPanel()
                panel.allowedContentTypes = GalleryImport.types
                panel.allowsMultipleSelection = true
                panel.prompt = "导入"
                panel.message = "导入到手机相册「\(target)」"
                guard panel.runModal() == .OK else { return }
                let urls = panel.urls
                Task { await importImages(urls, to: target, session: session) }
            } label: { Label("从 Finder 选取…", systemImage: "folder") }
        } label: {
            Label("导入图片", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.button).buttonStyle(WorkspaceAction())
        .help("导入到手机相册「\(target)」")
        .disabled(loading || error != nil || model.transferring || preparing)
    }

    private func toolbar(_ items: [MediaAsset]) -> some View {
        let selected = selection.indices
        return WorkspaceToolbar {
            albumMenu
            if error == nil && (!loading || !assets.isEmpty) {
                Text(selected.isEmpty ? "\(items.count) 项" : "已选 \(selected.count) 项")
                    .monospacedDigit().foregroundStyle(ink.muted).fixedSize()
            }
            Spacer(minLength: 0)
            zoomControls
            if compact {
                Picker("类型", selection: $kind) {
                    Text("全部").tag("全部类型")
                    Text("照片").tag("照片")
                    Text("视频").tag("视频")
                }.pickerStyle(.menu).labelsHidden().fixedSize()
            } else {
                Picker("类型", selection: $kind) {
                    Text("全部").tag("全部类型")
                    Text("照片").tag("照片")
                    Text("视频").tag("视频")
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            importMenu
            Button { exportItems(selected.compactMap { items.indices.contains($0) ? items[$0] : nil }) } label: {
                Label("保存原件", systemImage: "square.and.arrow.down")
            }.buttonStyle(WorkspaceAction(primary: true)).disabled(selected.isEmpty || loading || error != nil)
        }
    }

    private func previewToolbar(_ asset: MediaAsset, index: Int, count: Int) -> some View {
        WorkspaceToolbar {
            Button { previewing = false } label: {
                Label("返回图库", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 30, height: 30)
            }.buttonStyle(HoverRow()).help("返回图库")
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.date, format: .dateTime.year().month().day()).font(.headline)
                Text("\(asset.album) · \(formattedSize(asset.size))").font(.caption).foregroundStyle(ink.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            HStack(spacing: 6) {
                Button { move(-1, count: count) } label: {
                    Label("上一项", systemImage: "chevron.left").frame(width: 28, height: 30)
                }.disabled(index == 0)
                Text("\(index + 1) / \(count)").monospacedDigit().fixedSize()
                Button { move(1, count: count) } label: {
                    Label("下一项", systemImage: "chevron.right").frame(width: 28, height: 30)
                }.disabled(index + 1 == count)
            }.labelStyle(.iconOnly).buttonStyle(HoverRow())
            importMenu
            Button { exportItems([asset]) } label: {
                Label("保存原件", systemImage: "square.and.arrow.down")
            }.buttonStyle(WorkspaceAction(primary: true))
        }
    }

    var body: some View {
        let items = filtered
        let preview = previewing ? selection.current.flatMap { items.indices.contains($0) ? $0 : nil } : nil
        VStack(spacing: 0) {
            if let preview {
                previewToolbar(items[preview], index: preview, count: items.count)
            } else {
                toolbar(items)
            }
            Group {
                if loading && assets.isEmpty {
                    ProgressView("正在读取手机图库")
                } else if let error {
                    ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                } else if items.isEmpty {
                    ContentUnavailableView("没有可读取的本地媒体", systemImage: "photo.on.rectangle")
                } else {
                    GalleryWaterfall(model: model, assets: items, zoom: Int(zoom), selection: selection,
                                     reveal: reveal, click: click, deselect: { selection = GallerySelection() })
                        .id(galleryID)
                        .opacity(preview == nil ? 1 : 0)
                        .allowsHitTesting(preview == nil)
                        .accessibilityHidden(preview != nil)
                        .overlay {
                            if let preview {
                                GalleryPreview(model: model, asset: items[preview])
                                    .id(items[preview].id)
                                    .onTapGesture(count: 2) { previewing = false }
                            }
                        }
                        .padding(.horizontal, 24).padding(.top, 6)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .photosPicker(isPresented: $showingPhotos, selection: $pickedPhotos,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickedPhotos) { _, photos in
            guard !photos.isEmpty, let target = photoTarget else { return }
            pickedPhotos = []
            photoTarget = nil
            preparing = true
            Task {
                defer { preparing = false }
                await importPhotos(photos, to: target.album, session: target.session)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 780 } action: { compact = $0 }
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress { event in
            handle(event.key, modifiers: event.modifiers, count: items.count)
        }
        .onChange(of: album) { _, _ in resetGallery() }
        .onChange(of: kind) { _, _ in resetGallery() }
        .preference(key: LoadingBrowser.self, value: loading ? .gallery : nil)
        .task(id: refreshID) { await refresh() }
    }

    private func click(_ index: Int, modifiers: NSEvent.ModifierFlags, count: Int) {
        guard !model.transferring else { return }
        focused = true
        reveal = nil
        selection.select(index, modifiers: modifiers)
        if count == 2 && selection.current == index { previewing = true }
    }

    private func move(_ direction: Int, count: Int, extend: Bool = false) {
        focused = true
        selection.move(direction, count: count, extend: extend)
        reveal = selection.current
    }

    private func handle(_ key: KeyEquivalent, modifiers: EventModifiers, count: Int) -> KeyPress.Result {
        guard !model.transferring, !loading, error == nil, count > 0 else { return .ignored }
        switch key {
        case .space, .return:
            guard selection.current != nil else { return .ignored }
            previewing.toggle()
        case .escape:
            if previewing { previewing = false } else { selection = GallerySelection() }
        case .leftArrow, .rightArrow:
            move(key == .leftArrow ? -1 : 1, count: count, extend: !previewing && modifiers.contains(.shift))
        case "a" where modifiers.contains(.command) && !previewing:
            selection.selectAll(count: count)
        default: return .ignored
        }
        return .handled
    }

    private func resetGallery() {
        selection = GallerySelection()
        previewing = false
        reveal = nil
        galleryID = UUID()
    }

    private func refresh() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let result = try await model.gallery()
            guard !Task.isCancelled else { return }
            let updated = result.sorted { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
            guard updated != assets else { return }
            assets = updated
            if !albums.contains(album) { album = "全部相册" }
            resetGallery()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func exportItems(_ items: [MediaAsset]) {
        guard !items.isEmpty, let folder = chosenFolder() else { return }
        Task { await model.export(items, to: folder) }
    }

    private func importPhotos(_ photos: [PhotosPickerItem], to target: String, session: UUID) async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenMoor-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            var urls: [URL] = []
            for photo in photos {
                guard session == model.cacheID else { throw DesktopError("手机连接已改变") }
                model.notice = "正在读取图片 \(urls.count + 1)/\(photos.count)…"
                guard let data = try await photo.loadTransferable(type: Data.self) else {
                    throw DesktopError("无法读取所选图片")
                }
                let url = try await Task.detached(priority: .userInitiated) {
                    try GalleryImport.stage(data, in: directory)
                }.value
                urls.append(url)
            }
            await importImages(urls, to: target, session: session)
        } catch { model.notice = error.localizedDescription }
    }

    private func importImages(_ urls: [URL], to target: String, session: UUID) async {
        guard !urls.isEmpty else { return }
        guard session == model.cacheID, model.status.online else {
            model.notice = "手机连接已改变"
            return
        }
        guard !model.transferring else {
            model.notice = "请等待当前传输完成后再导入"
            return
        }
        await model.uploadGallery(urls, to: target)
        if session == model.cacheID { await refresh() }
    }
}

private struct GalleryPreview: View {
    let model: DesktopModel
    let asset: MediaAsset
    @State private var unavailable = false
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else if unavailable || !asset.canPreview {
                ContentUnavailableView("请保存原件后查看", systemImage: asset.video ? "video" : "photo")
            } else {
                ProgressView("正在读取预览")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
        .contentShape(Rectangle())
        .task(id: asset.id) {
            guard asset.canPreview else { return }
            image = await PreviewStore.shared.image(for: asset, edge: 1800, using: model)
            unavailable = image == nil
        }
    }
}

struct FileListing {
    let folders: [PhoneFile]
    let files: [PhoneFile]
    var count: Int { folders.count + files.count }

    init(_ entries: [PhoneFile], matching query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? entries : entries.filter { $0.name.localizedStandardContains(term) }
        folders = matches.filter(\.directory)
        files = matches.filter { !$0.directory }
    }

    func downloadable(_ ids: Set<String>) -> [PhoneFile] {
        guard !ids.isEmpty else { return [] }
        let items = files.filter { ids.contains($0.id) }
        return items.count == ids.count ? items : []
    }
}

struct FileHistory {
    struct Visit {
        var folder = ""
        var query = ""
        var selection: Set<String> = []

        func child(_ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }
        var parts: [String] { folder.split(separator: "/").map(String.init) }
    }

    var current = Visit()
    private(set) var previous: [Visit] = []
    private(set) var next: [Visit] = []

    mutating func open(_ folder: String) {
        guard folder != current.folder else { return }
        previous.append(current)
        next.removeAll()
        let parts = current.parts
        let depth = folder.split(separator: "/").count
        let child = depth < parts.count && parts.prefix(depth).joined(separator: "/") == folder ? parts[depth] : nil
        current = Visit(folder: folder, selection: child.map { [$0] } ?? [])
    }

    mutating func back() {
        guard let visit = previous.popLast() else { return }
        next.append(current)
        current = visit
    }

    mutating func forward() {
        guard let visit = next.popLast() else { return }
        previous.append(current)
        current = visit
    }
}

// The local copy belongs to Quick Look only. A cancelled request retains the
// directory until the bridge has finished writing, then discards it.
final class FilePreview {
    let url: URL
    private let directory: URL

    init(_ file: PhoneFile) throws {
        guard !file.directory, file.size >= 0, file.size <= 64 * 1024 * 1024 else {
            throw DesktopError("文件超过 64 MB，请先存到 Mac 再查看")
        }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenMoor-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(file.name, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct FileRequest: Equatable {
    let folder: String
    let refreshID: UUID
}

struct FilesPage: View {
    @ObservedObject var model: DesktopModel
    let refreshID: UUID
    @Environment(\.colorScheme) private var scheme
    @State private var history = FileHistory()
    @State private var entries: [PhoneFile] = []
    @State private var loading = true
    @State private var error: String?
    @State private var previewItem: PhoneFile?
    @State private var preview: FilePreview?
    @State private var previewURL: URL?
    @FocusState private var searching: Bool

    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var folder: String { history.current.folder }
    private var location: [String] { ["公共文件"] + history.current.parts }
    private var selected: Set<String> { history.current.selection }
    private var query: String { history.current.query }

    var body: some View {
        let listing = FileListing(entries, matching: query)
        let source = folder, session = model.cacheID
        VStack(spacing: 0) {
            toolbar(listing)
            FileTable(files: listing.folders + listing.files, selection: $history.current.selection,
                      location: source + "\0" + query, activate: activate, save: save, receive: receive,
                      send: { file, url in
                          try await model.copyFile(file, from: source, to: url, session: session)
                      }, cancel: cancelPreview, up: { go(to: history.current.parts.dropLast().joined(separator: "/")) })
                .disabled(loading || error != nil)
                .padding(.horizontal, 14)
                .overlay { placeholder(listing).allowsHitTesting(false) }
            footer(listing).padding(.horizontal, 24)
        }
        .preference(key: LoadingBrowser.self, value: loading ? .files : nil)
        .task(id: FileRequest(folder: folder, refreshID: refreshID)) { await refresh() }
        .task(id: previewItem) {
            guard let file = previewItem else { return }
            do {
                let copy = try FilePreview(file)
                try await model.previewFile(file, from: source, to: copy.url, session: session)
                guard !Task.isCancelled, previewItem == file, source == folder else { return }
                preview = copy
                previewURL = copy.url
            } catch {
                guard !Task.isCancelled, session == model.cacheID else { return }
                model.notice = error.localizedDescription
                cancelPreview()
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { if previewURL == nil { cancelPreview() } }
        .onChange(of: selected) {
            if let previewItem, selected != [previewItem.id] { cancelPreview() }
        }
        .onDisappear { cancelPreview() }
    }

    @ViewBuilder private func placeholder(_ listing: FileListing) -> some View {
        if loading && entries.isEmpty {
            ProgressView("正在读取公共文件")
        } else if let error {
            ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
        } else if entries.isEmpty {
            ContentUnavailableView("这个文件夹是空的", systemImage: "folder",
                                   description: Text("将 Mac 上的文件拖到这里。"))
        } else if listing.count == 0 {
            ContentUnavailableView("没有匹配的项目", systemImage: "magnifyingglass")
        }
    }

    private func toolbar(_ listing: FileListing) -> some View {
        let downloads = loading || error != nil ? [] : listing.downloadable(selected)
        return WorkspaceToolbar {
            HStack(spacing: 0) {
                Button { navigate { $0.back() } } label: {
                    Label("后退", systemImage: "chevron.left").frame(width: 30, height: 32)
                }.disabled(history.previous.isEmpty).opacity(history.previous.isEmpty ? 0.3 : 1)
                    .keyboardShortcut("[").help("后退  ⌘[")
                Button { navigate { $0.forward() } } label: {
                    Label("前进", systemImage: "chevron.right").frame(width: 30, height: 32)
                }.disabled(history.next.isEmpty).opacity(history.next.isEmpty ? 0.3 : 1)
                    .keyboardShortcut("]").help("前进  ⌘]")
            }
            .labelStyle(.iconOnly).font(.system(size: 15, weight: .medium)).buttonStyle(HoverRow())
            Text(location.last ?? "")
                .font(.system(size: 20, weight: .semibold))
                .lineLimit(1).truncationMode(.middle).help(location.joined(separator: " / "))
            Spacer(minLength: 0)
            searchField
            ViewThatFits(in: .horizontal) {
                actions(downloads).fixedSize()
                actions(downloads).labelStyle(.iconOnly)
            }
        }
    }

    private func actions(_ downloads: [PhoneFile]) -> some View {
        HStack(spacing: 10) {
            Button { save(downloads) } label: {
                Label("存到 Mac", systemImage: "square.and.arrow.down")
            }.buttonStyle(WorkspaceAction(primary: !downloads.isEmpty)).disabled(downloads.isEmpty).help("存到 Mac")
            Button { receive(chosenFiles(), nil) } label: {
                Label("发到手机", systemImage: "square.and.arrow.up")
            }.buttonStyle(WorkspaceAction(primary: downloads.isEmpty)).disabled(loading || error != nil).help("发到手机")
        }
    }

    private func search(_ value: String) {
        history.current.query = value
        history.current.selection.removeAll()
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button { searching = true } label: {
                Label("搜索此文件夹", systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.buttonStyle(.plain).foregroundStyle(ink.muted).keyboardShortcut("f")
            TextField("搜索此文件夹", text: Binding(get: { query }, set: search))
                .textFieldStyle(.plain).focused($searching)
                .foregroundStyle(query.isEmpty ? ink.muted : ink.text)
                .onExitCommand { search(""); searching = false }
            if !query.isEmpty {
                Button { search("") } label: {
                    Label("清除搜索", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }.buttonStyle(.plain).foregroundStyle(ink.muted)
            }
        }
        .padding(.horizontal, 10).frame(minWidth: 130, maxWidth: 192).frame(height: 34)
        .background(ink.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay { if searching { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
    }

    private func crumb(_ index: Int) -> some View {
        Button { go(to: location.dropFirst().prefix(index).joined(separator: "/")) } label: {
            HStack(spacing: 5) {
                Image(systemName: index == 0 ? "smartphone" : "folder.fill")
                Text(location[index]).lineLimit(1).truncationMode(.middle)
            }.padding(.horizontal, 5).frame(height: 25)
        }.buttonStyle(HoverRow()).help(location[index])
    }

    private var path: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                ForEach(location.indices, id: \.self) { index in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2) }
                    crumb(index)
                }
            }.fixedSize()
            HStack(spacing: 5) {
                if location.count > 1 {
                    Menu {
                        ForEach(location.indices.dropLast().reversed(), id: \.self) { index in
                            Button(location[index]) { go(to: location.dropFirst().prefix(index).joined(separator: "/")) }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize().help("上级文件夹")
                }
                crumb(location.count - 1)
            }
        }
    }

    private func footer(_ listing: FileListing) -> some View {
        let files = listing.downloadable(selected)
        return VStack(spacing: 0) {
            ink.line.frame(height: 1)
            HStack {
                path
                Spacer(minLength: 12)
                if previewItem != nil && preview == nil {
                    ProgressView().controlSize(.small)
                    Button("取消预览", action: cancelPreview).buttonStyle(.plain)
                } else if files.count == 1, let file = files.first {
                    Button { activate(file) } label: {
                        Label("快速查看", systemImage: "eye")
                            .padding(.horizontal, 7).frame(height: 25)
                    }.buttonStyle(HoverRow()).fixedSize().help("快速查看  空格")
                }
                if !loading && error == nil {
                    Text(selected.isEmpty ? "\(listing.count) 项" : "已选 \(selected.count) 项")
                        .monospacedDigit().fixedSize()
                }
            }.font(.system(size: 12)).foregroundStyle(ink.muted).frame(height: 40)
        }
    }

    private func cancelPreview() {
        previewItem = nil
        previewURL = nil
        preview = nil
    }

    private func activate(_ file: PhoneFile) {
        if file.directory { go(to: history.current.child(file.name)) }
        else if previewItem == file { cancelPreview() }
        else { previewItem = file }
    }

    private func go(to destination: String) {
        if folder != destination { navigate { $0.open(destination) } }
    }

    private func navigate(_ move: (inout FileHistory) -> Void) {
        cancelPreview()
        searching = false
        loading = true
        entries = []
        error = nil
        move(&history)
    }

    private func refresh() async {
        let current = folder
        loading = true
        error = nil
        defer { if current == folder && !Task.isCancelled { loading = false } }
        do {
            let contents = try await model.files(current)
            guard current == folder, !Task.isCancelled else { return }
            entries = contents
            history.current.selection.formIntersection(contents.map(\.id))
        } catch {
            guard current == folder, !Task.isCancelled else { return }
            entries = []
            self.error = error.localizedDescription
        }
    }

    private func save(_ files: [PhoneFile]) {
        let from = folder, session = model.cacheID
        guard !files.isEmpty, !files.contains(where: \.directory), let destination = chosenFolder() else { return }
        Task {
            guard session == model.cacheID else { return }
            await model.download(files, from: from, to: destination)
        }
    }

    private func receive(_ urls: [URL], _ target: PhoneFile?) {
        guard !urls.isEmpty else { return }
        let to = target.map { history.current.child($0.name) } ?? folder
        let session = model.cacheID
        Task {
            guard session == model.cacheID else { return }
            await model.upload(urls, to: to)
            if session == model.cacheID && to == folder { await refresh() }
        }
    }
}
