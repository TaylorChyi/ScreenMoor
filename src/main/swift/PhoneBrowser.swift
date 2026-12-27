import AVKit
import AppKit
import PhotosUI
import ImageIO
import SwiftUI
import QuickLook
import UniformTypeIdentifiers

struct MediaAsset: Codable, Hashable, Identifiable {
    let album: String
    let name: String
    let video: Bool
    let size: Int64
    let modified: Int64
    var receipt: String? = nil

    var date: Date { Date(timeIntervalSince1970: TimeInterval(modified)) }
    var canPreview: Bool { size <= 64 * 1024 * 1024 }
    var id: String { "\(album)\u{0}\(name)\u{0}\(modified)\u{0}\(size)" }
}

struct GalleryAlbum: Hashable, Identifiable {
    let name: String
    let photos: Int
    let videos: Int

    var id: String { name }
    var items: Int { photos + videos }
    var detail: String {
        ui("\(photos) 张照片 · \(videos) 个视频", "Photos: \(photos) · Videos: \(videos)")
    }

    static func grouped(_ assets: [MediaAsset]) -> [GalleryAlbum] {
        Dictionary(grouping: assets, by: \.album).map { name, assets in
            GalleryAlbum(name: name,
                         photos: assets.reduce(into: 0) { if !$1.video { $0 += 1 } },
                         videos: assets.reduce(into: 0) { if $1.video { $0 += 1 } })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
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

private func downloadsFolder() throws -> URL {
    let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
    let directory = downloads.appendingPathComponent("ScreenMoor", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    return directory
}

private func chosenFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = ui("选择", "Select")
    return panel.runModal() == .OK ? panel.url : nil
}

private func chosenFiles() -> [URL] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.prompt = ui("发送", "Send")
    return panel.runModal() == .OK ? panel.urls : []
}



@MainActor
final class PreviewStore {
    static let tileEdge = 512
    static let detailEdge = 1800

    private struct Request: Hashable {
        let asset: MediaAsset
        let edge: Int
        var key: NSString { "\(asset.id)/\(edge)" as NSString }
    }

    private let cache = NSCache<NSString, NSImage>()
    private let load: @MainActor (MediaAsset, Int) async -> NSImage?
    private var waiting: [Request] = []
    private var active = Set<MediaAsset>()
#if DESKTOP_TEST
    var queuedCount: Int { waiting.count }
#endif
    private var listeners: [Request: [UUID: CheckedContinuation<NSImage?, Never>]] = [:]

    init(load: @escaping @MainActor (MediaAsset, Int) async -> NSImage?) {
        self.load = load
        cache.countLimit = 128
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func tile(for asset: MediaAsset) -> NSImage? {
        cache.object(forKey: Request(asset: asset, edge: Self.tileEdge).key)
    }

    func image(for asset: MediaAsset, edge: Int) async -> NSImage? {
        guard asset.canPreview, !Task.isCancelled else { return nil }
        let request = Request(asset: asset, edge: edge)
        if let cached = cache.object(forKey: request.key) { return cached }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if listeners[request] == nil {
                    if edge == Self.detailEdge { waiting.insert(request, at: 0) }
                    else { waiting.append(request) }
                }
                listeners[request, default: [:]][id] = continuation
                startNext()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(request, id: id) }
        }
    }

    private func cancel(_ request: Request, id: UUID) {
        listeners[request]?.removeValue(forKey: id)?.resume(returning: nil)
        if listeners[request]?.isEmpty == true, let index = waiting.firstIndex(of: request) {
            waiting.remove(at: index)
            listeners[request] = nil
        }
    }

    // Match the three HDC workers. A detail request jumps the queue, but waits
    // for its own tile to finish so both sizes can share one original.
    private func startNext() {
        while active.count < 3, let index = waiting.firstIndex(where: { !active.contains($0.asset) }) {
            let request = waiting.remove(at: index)
            active.insert(request.asset)
            Task {
                let result = await load(request.asset, request.edge)
                if let result {
                    cache.setObject(result, forKey: request.key, cost: Int(result.size.width * result.size.height * 4))
                }
                active.remove(request.asset)
                if let replies = listeners.removeValue(forKey: request) {
                    for reply in replies.values { reply.resume(returning: result) }
                }
                startNext()
            }
        }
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

    // Work in viewport coordinates. Paging can take the preview beyond
    // the visible rows; in that case fade without moving the scroll position.
    func previewOrigin(_ index: Int, viewport: CGSize, scrollY: CGFloat) -> (scale: CGFloat, offset: CGSize)? {
        guard frames.indices.contains(index), viewport.width > 0, viewport.height > 0 else { return nil }
        let tile = frames[index].offsetBy(dx: 0, dy: -scrollY)
        guard CGRect(origin: .zero, size: viewport).intersects(tile) else { return nil }
        return (min(1, max(tile.width / viewport.width, tile.height / viewport.height)),
                CGSize(width: tile.midX - viewport.width / 2, height: tile.midY - viewport.height / 2))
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

    func originals(in items: [MediaAsset], previewing: Bool) -> [MediaAsset] {
        if previewing {
            guard let current, items.indices.contains(current) else { return [] }
            return [items[current]]
        }
        return indices.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    func dragIndices(from index: Int) -> IndexSet {
        indices.contains(index) ? indices : IndexSet(integer: index)
    }

    // Preview navigation must never change what Save, Copy or Drag will use on return.
    mutating func remap(from old: [MediaAsset], to new: [MediaAsset]) {
        guard !indices.isEmpty else { return }
        let ids = Set(indices.compactMap { old.indices.contains($0) ? old[$0].id : nil })
        let focus = current.flatMap { old.indices.contains($0) ? old[$0].id : nil }
        let start = anchor.flatMap { old.indices.contains($0) ? old[$0].id : nil }
        indices = IndexSet(new.indices.filter { ids.contains(new[$0].id) })
        current = indices.first { new[$0].id == focus } ?? indices.last
        anchor = indices.first { new[$0].id == start } ?? current
    }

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

// Retained only for this USB session. Do not keep an invisible gallery view playing or
// loading thumbnails, and never restore a selection against another phone's indices.
final class GalleryVisit {
    var album = "全部相册"
    var kind = "全部类型"
    var zoom = 0
    var selection = GallerySelection()
    var assets: [MediaAsset] = []
    var position = GalleryPosition()
}

final class GalleryPosition {
    var offset: CGFloat = 0
    var ratios: [Int: CGFloat] = [:]
}

struct GalleryMonth: Identifiable {
    let year, month, index: Int
    var id: Int { year * 100 + month }
    var label: String { ui("\(year) 年 \(month) 月", "\(year) / \(month)") }

    static func index(_ assets: [MediaAsset], calendar: Calendar = .current) -> [Self] {
        // Newest first. Reuse the month boundary for the entire run.
        var first = Date.distantFuture
        var result: [Self] = []
        for (i, item) in assets.enumerated() where item.date < first {
            let date = item.date
            guard let range = calendar.dateInterval(of: .month, for: date) else { continue }
            first = range.start
            result.append(Self(year: calendar.component(.year, from: date),
                               month: calendar.component(.month, from: date), index: i))
        }
        return result
    }
}

struct GalleryJump: Equatable {
    let index: Int
    let id = UUID()
}

private struct GalleryWaterfall: View {
    let model: DesktopModel
    let assets: [MediaAsset]
    let zoom: Int
    let selection: GallerySelection
    let reveal: Int?
    let jump: GalleryJump?
    let click: (Int, NSEvent.ModifierFlags, Int) -> Void
    let deselect: () -> Void
    let position: GalleryPosition
    let drag: (Int) -> [NSFilePromiseProvider]
    let preview: Int?
    let direction: Int
    let closePreview: () -> Void
    @Environment(\.workspaceMotionActive) private var motionActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var animate: Bool { motionActive && !reduceMotion }
    @State private var ratios: [Int: CGFloat] = [:]

    var body: some View {
        GeometryReader { bounds in
            let layout = GalleryLayout(width: bounds.size.width, count: assets.count, ratios: ratios.isEmpty ? position.ratios : ratios, zoom: zoom)
            GalleryViewport(layout: layout, height: bounds.size.height, cursor: reveal, jump: jump, assets: assets, position: position,
                            deselect: deselect, zoom: zoom, animateZoom: animate) { index in
                GalleryTile(model: model, asset: assets[index], animate: motionActive && preview == nil,
                            selected: selection.indices.contains(index),
                            click: { click(index, $0, $1) }, measured: { size in
                    guard size.width > 0, size.height > 0 else { return }
                    let ratio = size.height / size.width
                    if ratios.isEmpty { ratios = position.ratios }
                    if ratios[index] != ratio { ratios[index] = ratio }
                }, drag: { drag(index) })
            }
            .opacity(preview == nil ? 1 : 0)
            .allowsHitTesting(preview == nil)
            .accessibilityHidden(preview != nil)
            .overlay {
                if let preview {
                    ZStack {
                        GalleryPreview(model: model, asset: assets[preview])
                            .id(assets[preview].id)
                            .transition(pageTransition)
                    }
                    .animation(animate ? .easeOut(duration: 0.18) : nil, value: preview)
                    .onTapGesture(count: 2, perform: closePreview)
                    .transition(zoomTransition(preview, layout: layout, size: bounds.size))
                    .padding(.bottom, 24)
                }
            }
            .clipped()
            .animation(animate ? .easeInOut(duration: 0.26) : nil, value: preview != nil)
            .onDisappear { if !ratios.isEmpty { position.ratios = ratios } }
        }
    }

    private var pageTransition: AnyTransition {
        guard animate, direction != 0 else { return .identity }
        let travel = CGFloat(direction) * 52
        return .asymmetric(insertion: .offset(x: travel).combined(with: .opacity),
                           removal: .offset(x: -travel).combined(with: .opacity))
    }

    private func zoomTransition(_ index: Int, layout: GalleryLayout, size: CGSize) -> AnyTransition {
        guard animate else { return .identity }
        let viewport = CGSize(width: size.width, height: size.height - 24)
        guard let origin = layout.previewOrigin(index, viewport: viewport, scrollY: position.offset) else {
            return .opacity
        }
        return .scale(scale: origin.scale).combined(with: .offset(origin.offset)).combined(with: .opacity)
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
    let jump: GalleryJump?
    let assets: [MediaAsset]
    @State private var scrolling = false
    let position: GalleryPosition
    let deselect: () -> Void
    let zoom: Int
    let animateZoom: Bool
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
                        .animation(animateZoom ? .easeInOut(duration: 0.24) : nil, value: zoom)
                }
            }
            .padding(.bottom, 24)
        }
        .scrollPosition($scrollPosition)
        .onScrollPhaseChange { _, phase in scrolling = phase != .idle }
        .overlay(alignment: .topTrailing) {
            if scrolling && assets.indices.contains(firstVisible) {
                Text(assets[firstVisible].date, format: .dateTime.year().month().day())
                    .font(.callout.weight(.medium)).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule()).padding(12)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: jump) { _, requested in
            guard let index = requested?.index, layout.frames.indices.contains(index) else { return }
            scrollPosition.scrollTo(y: max(0, layout.frames[index].minY - 8))
        }
        .onAppear {
            if position.offset > 0 { scrollPosition.scrollTo(y: position.offset) }
        }
        .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.visibleRect.minY) } action: { _, y in
            position.offset = y
        }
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

// Defer collapsing a multiple selection until mouse-up. AppKit needs one promise
// per file, even for selected tiles that are currently outside the viewport.
private struct GalleryClick: NSViewRepresentable {
    let selected: Bool
    let click: (NSEvent.ModifierFlags, Int) -> Void
    let drag: () -> [NSFilePromiseProvider]

    final class HitArea: NSView, NSDraggingSource {
        var tile: GalleryClick?
        private var origin: NSPoint?
        private var deferredClick = false

        override func mouseDown(with event: NSEvent) {
            origin = event.locationInWindow
            deferredClick = tile?.selected == true && event.clickCount == 1 &&
                event.modifierFlags.intersection([.command, .shift]).isEmpty
            if !deferredClick { tile?.click(event.modifierFlags, event.clickCount) }
        }

        override func mouseUp(with event: NSEvent) {
            if deferredClick { tile?.click([], 1) }
            origin = nil
            deferredClick = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = origin, hypot(event.locationInWindow.x - start.x,
                                            event.locationInWindow.y - start.y) >= 4 else { return }
            origin = nil
            deferredClick = false
            guard let promises = tile?.drag(), !promises.isEmpty else { return }
            let point = convert(event.locationInWindow, from: nil)
            let count = promises.count
            let badge = NSImage(size: NSSize(width: 92, height: 46), flipped: false) { rect in
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14).fill()
                let title = "\(count)" as NSString
                let style: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 17),
                                                            .foregroundColor: NSColor.white]
                let size = title.size(withAttributes: style)
                title.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                           withAttributes: style)
                return true
            }
            let items = promises.map { promise in
                let item = NSDraggingItem(pasteboardWriter: promise)
                item.setDraggingFrame(NSRect(origin: point, size: badge.size), contents: badge)
                return item
            }
            beginDraggingSession(with: items, event: event, source: self).draggingFormation = .none
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation { context == .outsideApplication ? .copy : [] }
    }
    func makeNSView(context: Context) -> HitArea { HitArea() }
    func updateNSView(_ view: HitArea, context: Context) { view.tile = self }
}

let galleryMediaShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

struct GallerySelectionBorder: View {
    let ink: Ink

    var body: some View {
        ZStack {
            galleryMediaShape.strokeBorder(ink.paper, lineWidth: 4)
            galleryMediaShape.strokeBorder(ink.text, lineWidth: 3)
        }
    }
}

// Only the small icon redraws. A tile keeps its own rhythm as the grid reflows.
private struct PreviewIcon: View {
    let video: Bool
    let seed: Int
    let animate: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var visible = false

    var body: some View {
        let moving = animate && visible && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !moving)) { tick in
            let period = 2.2 + Double((seed >> 8) & 7) * 0.1
            let phase = tick.date.timeIntervalSinceReferenceDate / period + Double(seed & 255) / 256
            let angle = phase * 2 * .pi
            let lift = moving ? (1 - cos(angle)) / 2 : 0
            artwork(lift: lift, swing: moving && video ? 17 * sin(angle) : 0)
        }
        .frame(width: 40, height: 36)
        .onScrollVisibilityChange { visible = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // Build the rounded glyph once in local coordinates, centred on its pivot.
    private static let play: Path = {
        let top = CGPoint(x: -3.5, y: -6)
        let tip = CGPoint(x: 7, y: 0)
        let bottom = CGPoint(x: -3.5, y: 6)
        let radius: CGFloat = 1.25
        var path = Path()
        path.move(to: CGPoint(x: top.x, y: 0))
        path.addArc(tangent1End: top, tangent2End: tip, radius: radius)
        path.addArc(tangent1End: tip, tangent2End: bottom, radius: radius)
        path.addArc(tangent1End: bottom, tangent2End: top, radius: radius)
        path.closeSubpath()
        return path
    }()

    private func artwork(lift: Double, swing: Double) -> some View {
        let ink = Ink(dark: scheme == .dark)
        let line = GraphicsContext.Shading.color(ink.text.opacity(ink.dark ? 0.48 : 0.42))
        return Canvas { context, _ in
            context.translateBy(x: 20, y: 18 - 3 * lift)
            context.rotate(by: .degrees(-5 + 10 * lift))
            let frame = CGRect(x: -15, y: -11, width: 30, height: 22)
            context.stroke(Path(roundedRect: frame, cornerRadius: 4.5), with: line, lineWidth: 1.7)
            if video {
                context.rotate(by: .degrees(swing))
                context.fill(Self.play, with: line)
            } else {
                var hills = Path()
                hills.move(to: CGPoint(x: -11, y: 6))
                hills.addLine(to: CGPoint(x: -5, y: 0))
                hills.addLine(to: CGPoint(x: -1, y: 4))
                hills.addLine(to: CGPoint(x: 5, y: -2))
                hills.addLine(to: CGPoint(x: 11, y: 5))
                context.stroke(hills, with: line, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                let sun = CGRect(x: -10 + 6 * lift, y: -6 - 2.5 * lift, width: 4.5, height: 4.5)
                context.fill(Path(ellipseIn: sun), with: line)
            }
        }
    }
}

private struct GalleryTile: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: DesktopModel
    let asset: MediaAsset
    let animate: Bool
    let selected: Bool
    @Environment(\.workspaceMotionActive) private var motionActive
    let click: (NSEvent.ModifierFlags, Int) -> Void
    let measured: (CGSize) -> Void
    let drag: () -> [NSFilePromiseProvider]
    @State private var image: NSImage?
    @State private var readingTile = false

    var body: some View {
        ZStack {
            Color.primary.opacity(0.055)
            if let image {
                GeometryReader { rect in
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: rect.size.width, height: rect.size.height).clipped()
                }
            } else if readingTile {
                PreviewIcon(video: asset.video, seed: asset.id.hashValue, animate: animate)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: asset.video ? "video" : "photo")
                        .font(.system(size: 24, weight: .light))
                    if asset.video || !asset.canPreview { Text(formattedSize(asset.size)).font(.caption) }
                }.foregroundStyle(.secondary)
            }
        }
        .clipShape(galleryMediaShape)
        .overlay(alignment: .bottomLeading) {
            if asset.video && image != nil {
                Image(systemName: "play.fill").font(.caption).foregroundStyle(.white)
                    .padding(6).background(.black.opacity(0.6), in: Circle()).padding(7)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            GallerySelectionBorder(ink: Ink(dark: scheme == .dark))
                .opacity(selected ? 1 : 0)
                .animation(reduceMotion || !motionActive ? nil : .easeOut(duration: 0.17), value: selected)
                .allowsHitTesting(false)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Ink(dark: scheme == .dark).text)
                .background(Ink(dark: scheme == .dark).paper, in: Circle())
                .scaleEffect(selected ? 1 : 0.65)
                .opacity(selected ? 1 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(7)
                .animation(reduceMotion || !motionActive ? nil : .spring(duration: 0.22, bounce: 0.24), value: selected)
                .allowsHitTesting(false)
            GalleryClick(selected: selected, click: click, drag: drag)
        }
        .help("\(asset.album) / \(asset.name) · \(asset.date.formatted(date: .long, time: .omitted)) · \(formattedSize(asset.size))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.name)
        .accessibilityValue(Text(asset.date, style: .date))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { click([], 1) }
        .accessibilityAction(named: ui("打开", "Open")) { click([], 2) }
        .task(id: asset.id) {
            guard asset.canPreview else { return }
            readingTile = image == nil
            defer { readingTile = false }
            guard let preview = await model.previews.image(for: asset, edge: PreviewStore.tileEdge),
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
              extensions.contains(suffix) else { throw DesktopError(ui("不支持所选图片格式", "Unsupported image format")) }
        let url = directory.appendingPathComponent("IMG_" + UUID().uuidString).appendingPathExtension(suffix)
        try Scratch.checkSpace(Int64(data.count))
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }
}

// Snapshot the unfiltered counts once on opening. Moving the keyboard highlight
// must not switch albums or reset the gallery selection until confirmation.
struct AlbumMenuSelection {
    static let allAlbums = "全部相册"
    let choices: [(name: String, count: Int)]
    let selected: Int

    init(assets: [MediaAsset], current: String) {
        let counts = assets.reduce(into: [String: Int]()) { $0[$1.album, default: 0] += 1 }
        let sorted = counts.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        choices = [(Self.allAlbums, assets.count)] + sorted.map { ($0.key, $0.value) }
        selected = choices.firstIndex { $0.name == current } ?? 0
    }

    func panel(choose: @escaping (String) -> Void) -> WorkspaceMenu {
        WorkspaceMenu(title: ui("相册", "Album"), width: 234, items: choices.enumerated().map { index, item in
            MenuChoice(title: albumTitle(item.name), selected: index == selected, count: item.count) { choose(item.name) }
        }, pinnedCount: 1)
    }
}

private struct GalleryDropHint: View {
    let album: String
    let ink: Ink

    var body: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(ink.blue.opacity(0.09))
            .strokeBorder(ink.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [7, 6]))
            .overlay {
                Label(ui("松开以导入图片到手机相册「\(album)」", "Drop images into “\(album)” on your phone"),
                      systemImage: "photo.badge.plus")
                    .font(.headline).foregroundStyle(ink.text)
                    .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.vertical, 14)
                    .background(ink.paper, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(20)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
    }
}

struct GalleryPage: View {
    @ObservedObject var model: DesktopModel
    let refreshID: UUID
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive
    @FocusState private var focused: Bool
    @State private var assets: [MediaAsset] = []
    @State private var selection = GallerySelection()
    @State private var beforeClick = GallerySelection()
    @State private var album = "全部相册"
    @State private var openAlbums: AlbumMenuSelection?
    @State private var kind = "全部类型"
    @State private var galleryID = UUID()
    @State private var loading = true
    @State private var refreshing = false
    @State private var error: String?
    @State private var previewIndex: Int?
    @State private var previewDirection = 0
    private var previewing: Bool {
        get { previewIndex != nil }
        nonmutating set { previewIndex = newValue ? selection.current : nil }
    }
    @State private var reveal: Int?
    @State private var jump: GalleryJump?
    @State private var months: [GalleryMonth] = []
    @State private var heldSince: ContinuousClock.Instant?
    @State private var picking = false
    @State private var zoom = 0
    @State private var compact = false
    @State private var showingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var photoTarget: (session: UUID, album: String)?
    @State private var preparing = false
    @State private var dropTargeted = false

    private let visit: GalleryVisit

    init(model: DesktopModel, refreshID: UUID) {
        self.model = model
        self.refreshID = refreshID
        visit = model.galleryVisit
        _assets = State(initialValue: visit.assets)
        _album = State(initialValue: visit.album)
        _kind = State(initialValue: visit.kind)
        _zoom = State(initialValue: visit.zoom)
        _selection = State(initialValue: visit.selection)
    }

    private var canImport: Bool {
        model.status.online && !loading && error == nil && !model.transferring && !preparing
    }

    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var filtered: [MediaAsset] {
        if album == "全部相册" && kind == "全部类型" { return assets }
        return assets.filter { (album == "全部相册" || $0.album == album) &&
            (kind == "全部类型" || ($0.video ? "视频" : "照片") == kind) }
    }
    private var albumSummaries: [GalleryAlbum] { GalleryAlbum.grouped(assets) }
    private var albums: [String] { ["全部相册"] + albumSummaries.map(\.name) }

    private var albumMenu: some View {
        Button(action: showAlbums) {
            HStack(spacing: 7) {
                Text(albumTitle(album)).font(.system(size: compact ? 17 : 22, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(ink.muted)
                    .rotationEffect(.degrees(openAlbums == nil ? 0 : 180))
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .buttonStyle(HoverRow())
        .workspaceMenu(openAlbums?.panel { album = $0 }) { openAlbums = nil; focused = true }
        .accessibilityLabel(ui("相册", "Album")).accessibilityValue(albumTitle(album)).help(albumTitle(album))
    }

    private func showAlbums() {
        openAlbums = AlbumMenuSelection(assets: assets, current: album)
    }

    private var zoomControls: some View {
        HStack(spacing: 0) {
            Button { zoom -= 1 } label: {
                Label(ui("缩小缩略图", "Smaller thumbnails"), systemImage: "minus").frame(width: 34, height: 34)
            }.disabled(zoom <= -3).help(ui("缩小缩略图", "Smaller thumbnails"))
            ink.line.frame(width: 1, height: 14)
            Button { zoom += 1 } label: {
                Label(ui("放大缩略图", "Larger thumbnails"), systemImage: "plus").frame(width: 34, height: 34)
            }.disabled(zoom >= 2).help(ui("放大缩略图", "Larger thumbnails"))
        }
        .buttonStyle(HoverRow()).labelStyle(.iconOnly).fontWeight(.medium)
        .foregroundStyle(ink.text).fixedSize()
        .background(ink.text.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
    }

    private var kinds: [(value: String, title: String)] {
        [("全部类型", ui("全部", "All")), ("照片", ui("照片", "Photos")), ("视频", ui("视频", "Videos"))]
    }

    @ViewBuilder private var kindPicker: some View {
        if compact {
            let title = kinds.first { $0.value == kind }?.title ?? kind
            MenuTrigger(title: ui("类型", "Type"), width: 158) {
                kinds.map { option in
                    MenuChoice(title: option.title, selected: option.value == kind) { kind = option.value }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.muted)
                }
            }
            .buttonStyle(WorkspaceAction())
            .accessibilityValue(title)
        } else {
            HStack(spacing: 0) {
                ForEach(kinds, id: \.value) { option in
                    let selected = kind == option.value
                    Button { kind = option.value } label: {
                        Text(option.title)
                            .fontWeight(.medium)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 52, maxWidth: .infinity, minHeight: 30)
                            .background(selected ? ink.text.opacity(ink.dark ? 0.16 : 0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .buttonStyle(HoverRow())
            .foregroundStyle(ink.text)
            .padding(2)
            .background(ink.text.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ui("类型", "Type"))
        }
    }

    private var importMenu: some View {
        let target = GalleryImport.destination(album)
        return MenuTrigger(title: ui("发到手机", "Send to Phone"), pinnedCount: 2) {
            [
                MenuChoice(title: ui("从照片图库选取…", "Choose from Photos…"), icon: "photo.on.rectangle") {
                    photoTarget = (model.cacheID, target)
                    showingPhotos = true
                },
                MenuChoice(title: ui("从 Finder 选取…", "Choose from Finder…"), icon: "folder") {
                    let session = model.cacheID
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = GalleryImport.types
                    panel.allowsMultipleSelection = true
                    panel.prompt = ui("发到手机", "Send to Phone")
                    panel.message = ui("导入到手机相册「\(target)」", "Import to “\(target)” on your phone")
                    guard panel.runModal() == .OK else { return }
                    let urls = panel.urls
                    Task { await importImages(urls, to: target, session: session) }
                }
            ]
        } label: {
            HStack(spacing: 7) {
                if compact {
                    Label(ui("发到手机", "Send to Phone"), systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                } else {
                    Label(ui("发到手机", "Send to Phone"), systemImage: "square.and.arrow.up")
                }
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.muted)
            }
        }
        .buttonStyle(WorkspaceAction())
        .help(ui("发到手机相册「\(target)」", "Send to “\(target)” on your phone"))
        .disabled(!canImport)
    }

    private func toolbar(_ items: [MediaAsset]) -> some View {
        let selected = selection.indices
        let albumLayout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                  : AnyLayout(HStackLayout(spacing: 10))
        return WorkspaceToolbar {
            albumLayout {
                albumMenu
                if error == nil && (!loading || !assets.isEmpty) {
                    Text(selected.isEmpty ? ui("\(items.count) 项", "\(items.count) items") : ui("已选 \(selected.count) 项", "\(selected.count) selected"))
                        .monospacedDigit().foregroundStyle(ink.muted).fixedSize()
                        .font(compact ? .caption : .body)
                        .padding(.leading, compact ? 10 : 0)
                }
            }
            Spacer(minLength: 0)
            MenuTrigger(title: ui("按月份跳转", "Jump to month"), width: 176) {
                months.map { month in
                    MenuChoice(title: month.label, icon: "calendar") {
                        jump = GalleryJump(index: month.index)
                        focused = true
                    }
                }
            } label: {
                Image(systemName: "calendar").frame(width: 26, height: 30)
            }.buttonStyle(HoverRow()).help(ui("按月份跳转", "Jump to month")).disabled(months.isEmpty)
            zoomControls
            kindPicker.fixedSize()
            importMenu
            saveOriginals(selected.compactMap { items.indices.contains($0) ? items[$0] : nil })
        }
    }

    private func previewToolbar(_ asset: MediaAsset, index: Int, items: [MediaAsset]) -> some View {
        let count = items.count
        let marked = selection.indices.contains(index)
        let n = selection.indices.count
        let saveSelection = n > 1 || (picking && n > 0)
        return WorkspaceToolbar {
            Button { setPreview(nil) } label: {
                Label(ui("返回图库", "Back to gallery"), systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 30, height: 30)
            }.buttonStyle(HoverRow()).help(ui("返回图库", "Back to gallery"))
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.date, format: .dateTime.year().month().day()).font(.headline)
                Text("\(asset.album) · \(formattedSize(asset.size))").font(.caption).foregroundStyle(ink.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            HStack(spacing: 6) {
                Button { move(-1, count: count) } label: {
                    Label(ui("上一项", "Previous"), systemImage: "chevron.left").frame(width: 28, height: 30)
                }.disabled(index == 0)
                Text("\(index + 1) / \(count)").monospacedDigit().fixedSize()
                Button { move(1, count: count) } label: {
                    Label(ui("下一项", "Next"), systemImage: "chevron.right").frame(width: 28, height: 30)
                }.disabled(index + 1 == count)
            }.labelStyle(.iconOnly).buttonStyle(HoverRow())
            Button { togglePick(index) } label: {
                Label("\(n)", systemImage: marked ? "checkmark.circle.fill" : "circle")
                    .monospacedDigit().padding(.horizontal, 6).frame(height: 30)
            }.buttonStyle(HoverRow())
                .help(marked ? ui("取消选中  S", "Deselect  S") : ui("选中  S", "Select  S"))
                .accessibilityLabel(ui("已选 \(n) 项，按 S 切换当前项", "\(n) selected. S toggles this item."))
            if !compact { importMenu }
            saveOriginals(saveSelection ? selection.originals(in: items, previewing: false) : [asset],
                          batchLabel: saveSelection ? ui("存 \(n) 项", "Save \(n)") : nil)
        }
    }

    var body: some View {
        let items = filtered
        let preview = previewIndex.flatMap { items.indices.contains($0) ? $0 : nil }
        VStack(spacing: 0) {
            if let preview {
                previewToolbar(items[preview], index: preview, items: items)
            } else {
                toolbar(items)
            }
            Group {
                if loading && assets.isEmpty {
                    PhoneLoading(title: ui("正在读取手机图库", "Loading phone gallery"))
                } else if let error {
                    ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
                } else if items.isEmpty {
                    ContentUnavailableView(ui("没有可读取的本地媒体", "No local media available"), systemImage: "photo.on.rectangle")
                } else {
                    GalleryWaterfall(model: model,
                                     assets: items, zoom: zoom, selection: selection,
                                     reveal: reveal, jump: jump, click: click, deselect: { selection = GallerySelection() },
                                     position: visit.position, drag: { index in
                                         guard !model.transferring else { return [] }
                                         return model.dragOriginals(selection.dragIndices(from: index), in: items)
                                     }, preview: preview, direction: previewDirection, closePreview: { setPreview(nil) })
                        .id(galleryID)
                        .padding(.horizontal, 24).padding(.top, 6)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                ZStack {
                    if dropTargeted && canImport {
                        GalleryDropHint(album: GalleryImport.destination(album), ink: ink)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .allowsHitTesting(false)
                .animation(reduceMotion || !motionActive ? nil : .easeOut(duration: 0.18),
                           value: dropTargeted && canImport)
            }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted, perform: acceptDrop)
            if model.status.supported {
                PhotoSyncRow(model: model, ink: ink).padding(.horizontal, 24).padding(.vertical, 10)
            }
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
        .onGeometryChange(for: Bool.self) { [sidebar = model.sidebar] in
            let breakpoint: CGFloat = InterfaceSettings.shared.effectiveLanguage == .en ? 934 : 828
            return $0.size.width < breakpoint + (sidebar ? 0 : SidebarToggle.extraInset)
        } action: { compact = $0 }
        .focusable().focusEffectDisabled().focused($focused)
        .onDisappear {
            visit.album = album
            visit.kind = kind
            visit.selection = selection
            visit.assets = assets
            visit.zoom = zoom
        }
        .onReceive(model.galleryCopy) { copyOriginals(items) }
        .onKeyPress(phases: [.down, .repeat, .up]) { event in
            if event.key == .space {
                guard !loading, error == nil, !items.isEmpty else { return .ignored }
                if event.phase == .up { releaseSpace() }
                else if event.phase == .down {
                    if previewing { setPreview(nil) }
                    else if let index = selection.current {
                        heldSince = .now
                        setPreview(index)
                    } else { return .ignored }
                }
                return .handled
            }
            guard event.phase != .up, event.phase != .repeat || event.key == .leftArrow || event.key == .rightArrow else { return .ignored }
            return handle(event.key, modifiers: event.modifiers, count: items.count)
        }
        .onChange(of: focused) { _, active in if !active { releaseSpace(force: true) } }
        .onChange(of: motionActive) { _, active in if !active { releaseSpace(force: true) } }
        .task(id: galleryID) {
            let result = await Task.detached(priority: .utility) { GalleryMonth.index(items) }.value
            if !Task.isCancelled { months = result }
        }
        .onChange(of: model.sidebar) { _, _ in openAlbums = nil }
        .onChange(of: album) { _, _ in resetGallery() }
        .onChange(of: kind) { _, _ in resetGallery() }
        .preference(key: LoadingBrowser.self, value: refreshing ? .gallery : nil)
        .task(id: refreshID) { await refresh() }
    }

    private func releaseSpace(force: Bool = false) {
        guard let start = heldSince else { return }
        heldSince = nil
        if force || start.duration(to: .now) >= .milliseconds(260) { setPreview(nil) }
    }

    private func togglePick(_ index: Int) {
        selection.select(index, modifiers: .command)
        picking = true
        focused = true
    }

    private func setPreview(_ index: Int?, direction: Int = 0) {
        if index == nil { heldSince = nil; picking = false }
        guard previewIndex != index else { return }
        previewDirection = direction
        previewIndex = index
    }

    private func click(_ index: Int, modifiers: NSEvent.ModifierFlags, count: Int) {
        focused = true
        reveal = nil
        if count == 2 {
            if beforeClick.indices.count > 1 { selection = beforeClick }
            setPreview(index)
        } else {
            beforeClick = selection
            selection.select(index, modifiers: modifiers)
        }
    }

    private func move(_ direction: Int, count: Int, extend: Bool = false) {
        focused = true
        if let previewIndex {
            let next = previewIndex + direction
            if (0..<count).contains(next) { setPreview(next, direction: direction) }
            return
        }
        selection.move(direction, count: count, extend: extend)
        reveal = selection.current
    }

    private func copyOriginals(_ items: [MediaAsset]) {
        guard !loading, error == nil, !model.transferring else { return }
        let originals = previewIndex.flatMap { items.indices.contains($0) ? [items[$0]] : nil }
            ?? selection.originals(in: items, previewing: false)
        guard !originals.isEmpty else { return }
        let session = model.cacheID
        let change = NSPasteboard.general.changeCount
        Task { await model.copyToFinder(originals, session: session, change: change) }
    }

    private func handle(_ key: KeyEquivalent, modifiers: EventModifiers, count: Int) -> KeyPress.Result {
        guard !loading, error == nil, count > 0 else { return .ignored }
        switch key {
        case "s" where modifiers.isEmpty:
            guard let previewIndex else { return .ignored }
            togglePick(previewIndex)
        case .return:
            guard previewing || selection.current != nil else { return .ignored }
            setPreview(previewing ? nil : selection.current)
        case .escape:
            if previewing { setPreview(nil) } else { selection = GallerySelection() }
        case .leftArrow, .rightArrow:
            move(key == .leftArrow ? -1 : 1, count: count, extend: !previewing && modifiers.contains(.shift))
        case "c" where modifiers == .command:
            copyOriginals(filtered)
        case "a" where modifiers.contains(.command) && !previewing:
            selection.selectAll(count: count)
        default: return .ignored
        }
        return .handled
    }

    private func resetGallery() {
        selection = GallerySelection()
        heldSince = nil
        picking = false
        jump = nil
        previewDirection = 0
        openAlbums = nil
        previewing = false
        beforeClick = GallerySelection()
        reveal = nil
        visit.position = GalleryPosition()
        galleryID = UUID()
    }

    private func refresh() async {
        let session = model.cacheID
        let index = model.galleryIndex
        if let recent = index.cached("") { display(recent) }
        refreshing = true
        loading = assets.isEmpty
        error = nil
        defer {
            if !Task.isCancelled && session == model.cacheID {
                loading = false
                refreshing = false
            }
        }
        do {
            let result = try await index.read("") {
                try await model.gallery { snapshot in
                    if assets.isEmpty && !snapshot.isEmpty {
                        display(snapshot)
                        loading = false
                    }
                }
            }
            guard !Task.isCancelled, session == model.cacheID else { return }
            display(result)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled && session == model.cacheID { self.error = error.localizedDescription }
        }
    }

    private func display(_ updated: [MediaAsset]) {
        // The bridge already orders by descending timestamp, then name.
        guard updated != assets else { return }
        let previous = filtered
        let previewID = previewIndex.flatMap { previous.indices.contains($0) ? previous[$0].id : nil }
        assets = updated
        if !albums.contains(album) { album = "全部相册" }
        if previous.isEmpty {
            resetGallery()
        } else {
            let next = filtered
            selection.remap(from: previous, to: next)
            previewIndex = previewID.flatMap { id in next.firstIndex { $0.id == id } }
            let oldOffset = visit.position.offset
            visit.position = GalleryPosition()
            visit.position.offset = oldOffset
            galleryID = UUID()
        }
    }

    private func saveOriginals(_ items: [MediaAsset], batchLabel: String? = nil) -> some View {
        let ready = !items.isEmpty && !loading && error == nil && !model.transferring && !preparing
        let destination = ui("保存到「下载/ScreenMoor」", "Save to Downloads/ScreenMoor")
        let other = ui("选择其他文件夹…", "Choose another folder…")
        let session = model.cacheID
        func save(to folder: URL) {
            Task {
                guard session == model.cacheID else { return }
                await model.export(items, to: folder)
            }
        }
        func saveDefault() {
            do { save(to: try downloadsFolder()) }
            catch { model.notice = error.localizedDescription }
        }
        return HStack(spacing: 0) {
            Button(action: saveDefault) {
                Label(batchLabel ?? ui("存到 Mac", compact ? "Save" : "Save to Mac"), systemImage: "square.and.arrow.down")
                    .padding(.horizontal, 12).frame(height: 34).contentShape(Rectangle())
            }
            .help(destination).accessibilityLabel(destination)
            Rectangle().opacity(0.3).frame(width: 1, height: 16)
            MenuTrigger(title: ui("保存位置", "Save location"), width: 320) {
                [
                    MenuChoice(title: destination, icon: "arrow.down.circle", perform: saveDefault),
                    MenuChoice(title: other, icon: "folder") {
                        if let folder = chosenFolder() { save(to: folder) }
                    }
                ]
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .frame(width: 30, height: 34).contentShape(Rectangle())
            }.help(other)
        }
        .buttonStyle(.plain).fontWeight(.medium).fixedSize()
        .foregroundStyle(ready ? ink.paper : ink.muted)
        .background(ready ? ink.text : ink.text.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        .disabled(!ready)
    }

    private func importPhotos(_ photos: [PhotosPickerItem], to target: String, session: UUID) async {
        defer { if session == model.cacheID { model.preparingPhotos = nil } }
        let staged = StagedPhotos()
        let directory = staged.directory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            var urls: [URL] = []
            for photo in photos {
                guard session == model.cacheID else { throw DesktopError(ui("手机连接已改变", "Phone connection changed")) }
                model.preparingPhotos = ui("正在读取图片 \(urls.count + 1)/\(photos.count)…", "Reading image \(urls.count + 1)/\(photos.count)…")
                guard let data = try await photo.loadTransferable(type: Data.self) else {
                    throw DesktopError(ui("无法读取所选图片", "Cannot read the selected image"))
                }
                let url = try await Task.detached(priority: .userInitiated) {
                    try GalleryImport.stage(data, in: directory)
                }.value
                urls.append(url)
            }
            if session == model.cacheID { model.preparingPhotos = nil }
            await importImages(urls, to: target, session: session, staged: staged)
        } catch { model.notice = error.localizedDescription }
    }

    private func importImages(_ urls: [URL], to target: String, session: UUID, staged: StagedPhotos? = nil) async {
        guard !urls.isEmpty else { return }
        guard session == model.cacheID, model.status.online else {
            model.notice = ui("手机连接已改变", "Phone connection changed")
            return
        }
        guard !model.transferring else {
            model.notice = ui("请等待当前传输完成后再导入", "Wait for the current transfer before importing")
            return
        }
        await model.uploadGallery(urls, to: target, staged: staged)
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard canImport else { return false }
        let target = GalleryImport.destination(album)
        let session = model.cacheID
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                guard session == model.cacheID else { return }
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadObject(ofClass: NSURL.self) { object, _ in
                        let url = (object as? NSURL)?.filePathURL
                        let values = url.flatMap { try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) }
                        continuation.resume(returning: values?.isRegularFile == true && values?.isSymbolicLink == false ? url : nil)
                    }
                }
                if let url { urls.append(url) }
            }
            await importImages(urls, to: target, session: session)
        }
        return true
    }
}

private struct GalleryPreview: View {
    let model: DesktopModel
    let asset: MediaAsset
    @State private var playback: (file: FilePreview, player: AVPlayer, ratio: CGFloat?)?
    @State private var unavailable = false
    @State private var readingDetail = false
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let playback {
                VideoPlayer(player: playback.player)
                    .aspectRatio(playback.ratio, contentMode: .fit)
                    .clipShape(galleryMediaShape)
                    .onDisappear { playback.player.pause() }
            } else if !unavailable, let image = image ?? model.previews.tile(for: asset) {
                // The first transition frame precedes the async detail task.
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(galleryMediaShape)
                    .overlay(alignment: .bottomTrailing) {
                        if readingDetail {
                            ActivityDots().foregroundStyle(.white).padding(8)
                                .background(.black.opacity(0.65), in: Capsule()).padding(10)
                        }
                    }
            } else if unavailable || !asset.canPreview {
                ContentUnavailableView(ui("请保存原件后查看", "Save the original to view it"), systemImage: asset.video ? "video" : "photo")
            } else {
                PhoneLoading(title: ui("正在读取预览", "Loading preview"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .task(id: asset.id) {
            guard asset.canPreview else { return }
            if asset.video {
                let session = model.cacheID
                do {
                    // Skip intermediate video downloads while paging with held arrow keys.
                    image = model.previews.tile(for: asset)
                    readingDetail = true
                    defer { readingDetail = false }
                    try await Task.sleep(for: .milliseconds(100))
                    let file = try await model.movie(asset)
                    try Task.checkCancellation()
                    let source = AVURLAsset(url: file.url)
                    let playable = try await source.load(.isPlayable)
                    // Fit the clip to the visible frame, including portrait recordings.
                    var ratio: CGFloat?
                    if let track = try? await source.loadTracks(withMediaType: .video).first,
                       let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                        let frame = CGRect(origin: .zero, size: size).applying(transform)
                        if frame.width > 0, frame.height > 0 { ratio = frame.width / frame.height }
                    }
                    guard !Task.isCancelled, session == model.cacheID else { return }
                    guard playable else { unavailable = true; return }
                    playback = (file, AVPlayer(playerItem: AVPlayerItem(asset: source)), ratio)
                } catch {
                    guard !Task.isCancelled else { return }
                    image = nil
                    unavailable = true
                }
                return
            }
            image = model.previews.tile(for: asset)
            readingDetail = image != nil
            defer { readingDetail = false }
            if let full = await model.previews.image(for: asset, edge: PreviewStore.detailEdge), !Task.isCancelled {
                image = full
            }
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

final class FileVisit {
    var history = FileHistory()
    var location = ""
    var scrollY: CGFloat = 0
    var sort: NSSortDescriptor?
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
        if previous.count > 64 { previous.removeFirst() }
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

// Quick Look and gallery playback use private copies. A cancelled request retains the
// directory until the bridge has finished writing, then discards it.
final class FilePreview: Sendable {
    static let limit: Int64 = 64 * 1024 * 1024
    let url: URL
    private let directory: URL

    init(_ file: PhoneFile) throws {
        guard !file.directory, file.size >= 0, file.size <= Self.limit else {
            throw DesktopError(ui("文件超过 64 MB，请先存到 Mac 再查看", "Save files larger than 64 MB to your Mac before previewing"))
        }
        try Scratch.checkSpace(file.size)
        directory = Scratch.location()
        url = directory.appendingPathComponent(file.name, isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct StreamPreview: View {
    let file: PhoneFile
    let open: @MainActor () async throws -> PhoneStream
    @Environment(\.dismiss) private var dismiss
    @State private var stream: PhoneStream?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                .help(ui("关闭预览", "Close preview"))
                Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(formattedSize(file.size)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 16).frame(height: 44)
            ZStack {
                Color.black
                if failed {
                    ContentUnavailableView(ui("无法播放", "Unable to play"), systemImage: "play.slash",
                        description: Text(ui("请检查 USB 连接和文件格式，或将文件存到 Mac 后打开。",
                                             "Check the USB connection and file format, or save the file to your Mac.")))
                } else if let player, let item = player.currentItem {
                    VideoPlayer(player: player)
                        .onReceive(item.publisher(for: \.status)) { if $0 == .failed { failed = true } }
                        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                          object: item)) { _ in failed = true }
                } else {
                    ProgressView(ui("正在读取手机文件", "Reading from phone")).foregroundStyle(.white)
                }
            }
            .environment(\.colorScheme, .dark)
        }
        .frame(width: 768, height: 476)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            do {
                let source = try await open()
                guard !Task.isCancelled else { source.stop(); return }
                stream = source
                let video = source.makePlayer()
                player = video
                video.play()
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onChange(of: failed) { if failed { stop() } }
        .onDisappear { stop() }
    }

    private func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        stream?.stop()
        player = nil
        stream = nil
    }
}

private struct FileRequest: Equatable {
    let folder: String
    let refreshID: UUID
}

struct FilesPage: View {
    @ObservedObject var model: DesktopModel
    let refreshID: UUID
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceMotionActive) private var motionActive
    @State private var folderName = ""
    @State private var creatingFolder = false
    @State private var fileMenu: WorkspaceMenu?
    @State private var deleting: [PhoneFile] = []
    @State private var promptSession = UUID()
    @State private var promptFolder = ""
    @State private var history = FileHistory()
    @State private var navigationDirection = 0
    @State private var entries: [PhoneFile] = []
    @State private var loading = true
    @State private var refreshing = false
    @State private var error: String?
    @State private var mediaItem: PhoneFile?
    @State private var previewItem: PhoneFile?
    @State private var preview: FilePreview?
    @State private var previewURL: URL?
    @State private var moveFeedback: FileMoveFeedback?
    @FocusState private var searching: Bool
    private let visit: FileVisit

    init(model: DesktopModel, refreshID: UUID) {
        self.model = model
        self.refreshID = refreshID
        visit = model.fileVisit
        _history = State(initialValue: visit.history)
    }

    private var ink: Ink { Ink(dark: scheme == .dark) }
    private var folder: String { history.current.folder }
    private var location: [String] { [ui("公共文件", "Shared files")] + history.current.parts }
    private var selected: Set<String> { history.current.selection }
    private var query: String { history.current.query }

    var body: some View {
        let listing = FileListing(entries, matching: query)
        let source = folder, session = model.cacheID
        let animate = motionActive && !reduceMotion
        let travel: CGFloat = animate && !loading && error == nil ? CGFloat(navigationDirection) * 20 : 0
        VStack(spacing: 0) {
            toolbar(listing)
            if model.needsFileTransferGuide { usbFileGuide }
            FileTable(files: listing.folders + listing.files, selection: $history.current.selection,
                      location: source + "\0" + query, activate: activate, save: save, receive: receive,
                      send: { file, url in
                          try await model.copyFile(file, from: source, to: url, session: session)
                      }, cancel: cancelPreview, up: { go(to: history.current.parts.dropLast().joined(separator: "/")) },
                      session: session, folder: source,
                      edit: { edit in
                          guard session == model.cacheID, source == folder else { return }
                          if case .delete(let files) = edit {
                              promptSession = session
                              promptFolder = source
                              deleting = files
                          } else { apply(edit) }
                      }, newFolder: newFolder, quickLook: quickLook, showMenu: { fileMenu = $0 },
                      copyNotice: { if session == model.cacheID { model.notice = $0 } },
                      busy: model.transferring, visit: visit, pin: { file in
                          model.pin(history.current.child(file.name), session: session)
                      }, motionActive: motionActive, reduceMotion: reduceMotion, moveFeedback: moveFeedback)
                .workspaceMenu(fileMenu) { fileMenu = nil }
                .onChange(of: loading) { fileMenu = nil }
                .onChange(of: model.transferring) { fileMenu = nil }
                .onChange(of: session) { fileMenu = nil; cancelPreview() }
                .onChange(of: source) { fileMenu = nil }
                .onDisappear { fileMenu = nil }
                .disabled(loading || error != nil)
                .padding(.horizontal, 14)
                .overlay { placeholder(listing).allowsHitTesting(false) }
                // Let the native table keep its selection, responder and scroll state.
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: loading ? nil : folder) { table, x in
                    table.offset(x: animate ? x : 0)
                } keyframes: { _ in
                    MoveKeyframe(travel)
                    CubicKeyframe(0, duration: 0.19)
                }
                .clipped()
            footer(listing).padding(.horizontal, 24)
        }
        .alert(ui("新建文件夹", "New Folder"), isPresented: $creatingFolder) {
            TextField(ui("名称", "Name"), text: $folderName)
            Button(ui("取消", "Cancel"), role: .cancel) {}
            Button(ui("创建", "Create")) {
                if promptSession == model.cacheID && promptFolder == folder { apply(.create(folderName)) }
            }.disabled(!DesktopModel.validFileComponent(folderName) || entries.contains { $0.name == folderName })
        }
        .alert(deleteTitle, isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } }),
               presenting: deleting) { files in
            Button(ui("取消", "Cancel"), role: .cancel) {}
            Button(ui("永久删除", "Delete Permanently"), role: .destructive) {
                if promptSession == model.cacheID && promptFolder == folder { apply(.delete(files)) }
            }
        } message: { _ in
            Text(ui("文件不会移入废纸篓。此操作无法撤销。", "Files will bypass the Bin. This cannot be undone."))
        }
        .preference(key: LoadingBrowser.self, value: refreshing ? .files : nil)
        .task(id: FileRequest(folder: folder, refreshID: refreshID)) { await refresh() }
        .onChange(of: model.fileDestination) { _, folder in
            guard let folder else { return }
            model.clearDestination()
            go(to: folder)
        }
        .task(id: previewItem) {
            guard let file = previewItem else { return }
            do {
                let copy = try await model.previewFile(file, from: source, session: session)
                guard !Task.isCancelled, previewItem == file, source == folder else { return }
                preview = copy
                previewURL = copy.url
            } catch {
                guard !Task.isCancelled, session == model.cacheID else { return }
                model.notice = error.localizedDescription
                cancelPreview()
            }
        }
        .sheet(item: $mediaItem) { file in
            StreamPreview(file: file) {
                try await model.streamFile(file, from: source, session: session)
            }
        }
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { if previewURL == nil, mediaItem == nil { cancelPreview() } }
        .onChange(of: selected) {
            if let previewItem, selected != [previewItem.id] { cancelPreview() }
        }
        .onDisappear {
            visit.history = history
            cancelPreview()
        }
    }

    private var usbFileGuide: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "cable.connector")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ink.blue)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(ui("USB 连接方式请选择「传输文件」",
                        "Choose File transfer for the USB connection"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink.text)
                Text(ui("如果选错，请拔下数据线重新连接，再选择「传输文件」。投屏和文件浏览可以同时使用。",
                        "If you chose another mode, unplug and reconnect the cable, then select File transfer. Mirroring and file browsing work together."))
                    .font(.system(size: 12))
                    .foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(ink.blue.opacity(scheme == .dark ? 0.12 : 0.07),
                    in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 24).padding(.bottom, 10)
    }

    @ViewBuilder private func placeholder(_ listing: FileListing) -> some View {
        if loading && entries.isEmpty {
            PhoneLoading(title: ui("正在读取公共文件", "Loading shared files"))
        } else if let error {
            ContentUnavailableView(error, systemImage: "exclamationmark.triangle")
        } else if entries.isEmpty {
            ContentUnavailableView(ui("这个文件夹是空的", "This folder is empty"), systemImage: "folder",
                                   description: Text(ui("将 Mac 上的文件拖到这里。", "Drag files here from your Mac.")))
        } else if listing.count == 0 {
            ContentUnavailableView(ui("没有匹配的项目", "No matching items"), systemImage: "magnifyingglass")
        }
    }

    private func toolbar(_ listing: FileListing) -> some View {
        let downloads = loading || error != nil ? [] : listing.downloadable(selected)
        return WorkspaceToolbar {
            HStack(spacing: 0) {
                Button { navigate(back: true) { $0.back() } } label: {
                    Label(ui("后退", "Back"), systemImage: "chevron.left").frame(width: 30, height: 32)
                }.disabled(history.previous.isEmpty).opacity(history.previous.isEmpty ? 0.3 : 1)
                    .keyboardShortcut("[").help(ui("后退  ⌘[", "Back  ⌘["))
                Button { navigate { $0.forward() } } label: {
                    Label(ui("前进", "Forward"), systemImage: "chevron.right").frame(width: 30, height: 32)
                }.disabled(history.next.isEmpty).opacity(history.next.isEmpty ? 0.3 : 1)
                    .keyboardShortcut("]").help(ui("前进  ⌘]", "Forward  ⌘]"))
            }
            .labelStyle(.iconOnly).font(.system(size: 15, weight: .medium)).buttonStyle(HoverRow())
            ZStack(alignment: .leading) {
                Text(location.last ?? "")
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .id(folder)
                    .transition(folderTransition)
            }
            .animation(reduceMotion || !motionActive ? nil : .easeOut(duration: 0.18), value: folder)
            .help(location.joined(separator: " / "))
            Spacer(minLength: 0)
            searchField
            ViewThatFits(in: .horizontal) {
                actions(downloads).fixedSize()
                actions(downloads).labelStyle(.iconOnly)
            }.disabled(model.transferring)
        }
    }

    private func actions(_ downloads: [PhoneFile]) -> some View {
        HStack(spacing: 10) {
            Button(action: newFolder) {
                Image(systemName: "folder.badge.plus").frame(width: 30, height: 32)
            }.buttonStyle(HoverRow()).keyboardShortcut("n", modifiers: [.command, .shift])
                .help(ui("新建文件夹  ⇧⌘N", "New Folder  ⇧⌘N"))
                .accessibilityLabel(ui("新建文件夹", "New Folder")).disabled(loading || error != nil)
            Button { save(downloads) } label: {
                Label(ui("存到 Mac", "Save to Mac"), systemImage: "square.and.arrow.down")
            }.buttonStyle(WorkspaceAction(primary: !downloads.isEmpty)).disabled(downloads.isEmpty).help(ui("存到 Mac", "Save to Mac"))
            Button { receive(chosenFiles(), nil) } label: {
                Label(ui("发到手机", "Send to phone"), systemImage: "square.and.arrow.up")
            }.buttonStyle(WorkspaceAction(primary: downloads.isEmpty)).disabled(loading || error != nil).help(ui("发到手机", "Send to phone"))
        }
    }

    private func search(_ value: String) {
        history.current.query = value
        history.current.selection.removeAll()
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Button { searching = true } label: {
                Label(ui("搜索此文件夹", "Search this folder"), systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.buttonStyle(.plain).foregroundStyle(ink.muted).keyboardShortcut("f")
            TextField(ui("搜索此文件夹", "Search this folder"), text: Binding(get: { query }, set: search))
                .textFieldStyle(.plain).focused($searching)
                .foregroundStyle(query.isEmpty ? ink.muted : ink.text)
                .onExitCommand { search(""); searching = false }
            if !query.isEmpty {
                Button { search("") } label: {
                    Label(ui("清除搜索", "Clear search"), systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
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
            .id(location.dropFirst().prefix(index).joined(separator: "/"))
            .transition(folderTransition)
    }

    private var folderTransition: AnyTransition {
        if reduceMotion || !motionActive { return .identity }
        let travel = CGFloat(navigationDirection) * 14
        return .asymmetric(insertion: .offset(x: travel).combined(with: .opacity),
                           removal: .offset(x: -travel).combined(with: .opacity))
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
                    MenuTrigger(title: ui("上级文件夹", "Parent folders"), width: 236) {
                        location.indices.dropLast().reversed().map { index in
                            MenuChoice(title: location[index], icon: index == 0 ? "smartphone" : "folder") {
                                go(to: location.dropFirst().prefix(index).joined(separator: "/"))
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 26, height: 25) }
                        .buttonStyle(HoverRow()).fixedSize().help(ui("上级文件夹", "Parent folders"))
                }
                crumb(location.count - 1)
            }
        }
        .animation(reduceMotion || !motionActive ? nil : .easeOut(duration: 0.18), value: folder)
    }

    private func footer(_ listing: FileListing) -> some View {
        let files = listing.downloadable(selected)
        return VStack(spacing: 0) {
            ink.line.frame(height: 1)
            HStack {
                path
                Spacer(minLength: 12)
                if previewItem != nil && preview == nil {
                    ActivityDots()
                    Button(ui("取消预览", "Cancel preview"), action: cancelPreview).buttonStyle(.plain)
                } else if files.count == 1, let file = files.first {
                    Button { quickLook(file) } label: {
                        Label(ui("快速查看", "Quick Look"), systemImage: "eye")
                            .padding(.horizontal, 7).frame(height: 25)
                    }.buttonStyle(HoverRow()).fixedSize().help(ui("快速查看  空格", "Quick Look  Space"))
                }
                if !loading && error == nil {
                    Text(selected.isEmpty ? ui("\(listing.count) 项", "\(listing.count) items") : ui("已选 \(selected.count) 项", "\(selected.count) selected"))
                        .monospacedDigit().fixedSize()
                }
            }.font(.system(size: 12)).foregroundStyle(ink.muted).frame(height: 40)
        }
    }

    private func cancelPreview() {
        mediaItem = nil
        previewItem = nil
        previewURL = nil
        preview = nil
    }

    private func activate(_ file: PhoneFile) {
        if file.directory { go(to: history.current.child(file.name)); return }
        guard file.canOpenOnMac else { quickLook(file); return }
        cancelPreview()
        let source = folder, session = model.cacheID
        Task { @MainActor in
            do {
                let directory = try downloadsFolder()
                let url = file.openDestination(in: directory)
                try await model.copyFile(file, from: source, to: url, session: session, opening: true)
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      !FileManager.default.isExecutableFile(atPath: url.path),
                      NSWorkspace.shared.open(url) else {
                    throw DesktopError(ui("无法打开文件，请查看下载目录中的 ScreenMoor 文件夹",
                                          "Couldn’t open the file. Check ScreenMoor in Downloads."))
                }
            } catch { model.notice = error.localizedDescription }
        }
    }

    private func quickLook(_ file: PhoneFile) {
        if !file.directory, PhoneStream.supports(file.name) {
            cancelPreview()
            mediaItem = file
            return
        }
        if previewItem == file { cancelPreview() }
        else { previewItem = file }
    }

    private func go(to destination: String) {
        if folder != destination { navigate { $0.open(destination) } }
    }

    private func navigate(back: Bool = false, _ move: (inout FileHistory) -> Void) {
        cancelPreview()
        searching = false
        error = nil
        let previous = folder
        move(&history)
        if previous != folder {
            let up = previous.split(separator: "/").count > history.current.parts.count
            navigationDirection = back || up ? -1 : 1
        }
        let cached = model.folderIndex.cached(folder)
        entries = cached ?? []
        loading = cached == nil
    }

    private func refresh() async {
        let current = folder, session = model.cacheID
        refreshing = true
        let index = model.folderIndex
        if let cached = index.cached(current) {
            entries = cached
            loading = false
        } else {
            loading = true
        }
        error = nil
        defer {
            if current == folder && session == model.cacheID && !Task.isCancelled {
                loading = false
                refreshing = false
            }
        }
        do {
            let contents = try await index.read(current) { try await model.files(current) }
            guard current == folder, session == model.cacheID, !Task.isCancelled else { return }
            entries = contents
            history.current.selection.formIntersection(contents.map(\.id))
        } catch is CancellationError {
        } catch {
            guard current == folder, session == model.cacheID, !Task.isCancelled else { return }
            entries = []
            self.error = error.localizedDescription
        }
    }

    private func save(_ files: [PhoneFile]) {
        let from = folder, session = model.cacheID
        guard !model.transferring, !files.isEmpty, !files.contains(where: \.directory), let destination = chosenFolder() else { return }
        Task {
            guard session == model.cacheID else { return }
            await model.download(files, from: from, to: destination)
        }
    }

    private var deleteTitle: String {
        if deleting.count == 1, let name = deleting.first?.name {
            return ui("从手机永久删除“\(name)”？", "Permanently delete “\(name)” from the phone?")
        }
        return ui("从手机永久删除 \(deleting.count) 个文件？", "Permanently delete \(deleting.count) files from the phone?")
    }

    private func newFolder() {
        guard !model.transferring else { return }
        let base = ui("未命名文件夹", "untitled folder")
        var name = base, suffix = 2
        let names = Set(entries.map(\.name))
        while names.contains(name) { name = "\(base) \(suffix)"; suffix += 1 }
        folderName = name
        promptFolder = folder
        promptSession = model.cacheID
        creatingFolder = true
    }

    private func apply(_ edit: FileEdit) {
        let current = folder, session = model.cacheID
        let selection: Set<String>
        switch edit {
        case .rename(_, let name), .create(let name):
            guard DesktopModel.validFileComponent(name) else {
                model.notice = ui("文件或文件夹名称无效", "Invalid file or folder name")
                return
            }
            guard !entries.contains(where: { $0.name == name }) else {
                model.notice = ui("已有同名项目", "An item with that name already exists")
                return
            }
            selection = [name]
        case .delete: selection = []
        case .copy(let files, _, let to), .move(let files, _, let to):
            selection = to == current ? Set(files.map(\.name)) : []
        }
        cancelPreview()
        Task {
            let done = await model.editFiles(edit, in: current, session: session)
            guard current == folder, session == model.cacheID else { return }
            if done {
                if case .move(_, _, let to) = edit {
                    moveFeedback = FileMoveFeedback(destination: to)
                }
                if !selection.isEmpty { history.current.query = "" }
                history.current.selection = selection
            }
            await refresh()
        }
    }

    private func receive(_ urls: [URL], _ target: PhoneFile?) {
        guard !model.transferring, !urls.isEmpty else { return }
        let to = target.map { history.current.child($0.name) } ?? folder
        let session = model.cacheID
        Task {
            guard session == model.cacheID else { return }
            await model.upload(urls, to: to)
        }
    }
}

private func albumTitle(_ name: String) -> String {
    name == "全部相册" ? ui(name, "All albums") : name
}
