import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension PhoneFile {
    var contentType: UTType {
        if directory { return .folder }
        return UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
    }

    // Only hand familiar document and media types to Launch Services.
    var canOpenOnMac: Bool {
        guard !directory else { return false }
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf", "txt", "rtf", "md", "csv", "docx", "xlsx", "pptx", "pages", "numbers", "key",
             "png", "jpg", "jpeg", "heic", "webp", "gif", "tif", "tiff", "bmp",
             "mp4", "mov", "m4v", "mkv", "mp3", "wav", "m4a", "aac", "flac": return true
        default: return false
        }
    }

    func openDestination(in folder: URL) -> URL {
        let original = folder.appendingPathComponent(name, isDirectory: false)
        var candidate = original
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let stem = original.deletingPathExtension().lastPathComponent
            candidate = folder.appendingPathComponent("\(stem) \(number).\(original.pathExtension)", isDirectory: false)
            number += 1
        }
        return candidate
    }

    var kind: String {
        if directory { return ui("文件夹", "Folder") }
        let ext = (name as NSString).pathExtension.uppercased()
        if ext.isEmpty { return ui("文件", "File") }
        let type = contentType
        if type.conforms(to: .image) { return ui("\(ext) 图像", "\(ext) image") }
        if type.conforms(to: .movie) { return ui("\(ext) 视频", "\(ext) video") }
        if type.conforms(to: .audio) { return ui("\(ext) 音频", "\(ext) audio") }
        if type.conforms(to: .archive) { return ui("\(ext) 压缩包", "\(ext) archive") }
        if type.conforms(to: .text) || type.conforms(to: .pdf) { return ui("\(ext) 文稿", "\(ext) document") }
        return ui("\(ext) 文件", "\(ext) file")
    }
}

enum FileColumn: String, CaseIterable {
    case name = "名称", size = "大小", kind = "种类"

    func sorted(_ items: [PhoneFile], ascending: Bool) -> [PhoneFile] {
        // Cache the system type descriptions once per sort, not per comparison.
        let kinds = self == .kind ? items.map(\.kind) : []
        return items.indices.sorted { i, j in
            let a = items[i], b = items[j]
            if a.directory != b.directory { return a.directory }
            if self == .size && a.size != b.size { return ascending ? a.size < b.size : a.size > b.size }
            if self == .kind {
                let order = kinds[i].localizedStandardCompare(kinds[j])
                if order != .orderedSame { return order == (ascending ? .orderedAscending : .orderedDescending) }
            }
            return a.name.localizedStandardCompare(b.name) == (ascending ? .orderedAscending : .orderedDescending)
        }.map { items[$0] }
    }
}

// Advertise a local destination without putting the phone path on the drag pasteboard.
final class FolderPromiseProvider: NSFilePromiseProvider {
    static let pin = NSPasteboard.PasteboardType("com.taylorchyi.screenmoor.folder")
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [Self.pin]
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == Self.pin { return Data([1]) }
        return super.pasteboardPropertyList(forType: type)
    }
}

// AppKit holds its delegate weakly. Keep the request alive on the promise itself,
// including when Finder requests the bytes after the user has changed folders.
final class PhoneFilePromise: NSObject, NSFilePromiseProviderDelegate {
    let file: PhoneFile
    let write: @MainActor (URL) async throws -> Void

    init(_ file: PhoneFile, write: @escaping @MainActor (URL) async throws -> Void) {
        self.file = file
        self.write = write
    }

    func provider() -> NSFilePromiseProvider {
        let type = file.contentType
        let provider = file.directory ? FolderPromiseProvider(fileType: type.identifier, delegate: self)
            : NSFilePromiseProvider(fileType: type.conforms(to: .data) ? type.identifier : UTType.data.identifier, delegate: self)
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        file.name
    }

    // Finder can request every promised original at once. Keep just one device
    // write in flight and finish each request exactly once, even on disconnect.
    @MainActor private static var lastWrite: Task<Void, Never>?
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        Task { @MainActor in
            let previous = Self.lastWrite
            Self.lastWrite = Task {
                await previous?.value
                do { try await write(url); completionHandler(nil) }
                catch { completionHandler(error) }
            }
        }
    }
}

enum FileEdit {
    case create(String)
    case rename(PhoneFile, String)
    case copy([PhoneFile], from: String, to: String)
    case move([PhoneFile], from: String, to: String)
    case delete([PhoneFile])
}

struct FileMove {
    let session: UUID
    let folder: String
    let files: [PhoneFile]

    func allows(_ target: String, session: UUID) -> Bool {
        guard session == self.session, !files.isEmpty, folder != target else { return false }
        return !files.contains { file in
            let source = folder.isEmpty ? file.name : folder + "/" + file.name
            return target == source || target.hasPrefix(source + "/")
        }
    }
}

struct FileTable: NSViewRepresentable {
    let files: [PhoneFile]
    @Binding var selection: Set<String>
    let location: String
    let activate: (PhoneFile) -> Void
    let save: ([PhoneFile]) -> Void
    let receive: ([URL], PhoneFile?) -> Void
    let send: (PhoneFile, URL) async throws -> Void
    let cancel: () -> Void
    let up: () -> Void
    let session: UUID
    let folder: String
    let edit: (FileEdit) -> Void
    let newFolder: () -> Void
    let quickLook: (PhoneFile) -> Void
    let showMenu: (WorkspaceMenu) -> Void
    var navigateHistory: (Int) -> Void = { _ in }
    var springNavigate: (PhoneFile, CGFloat) -> Void = { _, _ in }
    var springRestore: () -> Void = {}
    var springCommit: () -> Void = {}
    var nameError: (PhoneFile, String) -> String? = { _, _ in nil }
    var copyNotice: (String) -> Void = { _ in }
    var busy = false
    var queueReady: Bool
    var visit: FileVisit? = nil
    var pin: ((PhoneFile) -> Void)?
    var motionActive = true
    var reduceMotion = false
    var moveFeedback: FileMoveFeedback? = nil
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = BrowserScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = 12
        let table = BrowserTable()
        table.style = .inset
        table.backgroundColor = .clear
        table.headerView = BrowserHeader(frame: table.headerView?.frame ?? .zero)
        table.rowHeight = 30
        table.intercellSpacing = NSSize(width: 10, height: 2)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for field in FileColumn.allCases {
            let column = NSTableColumn(identifier: .init(field.rawValue))
            column.title = field.rawValue
            column.minWidth = field == .name ? 140 : 75
            column.width = field == .name ? 160 : field == .size ? 95 : 150
            column.resizingMask = field == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
            table.addTableColumn(column)
        }
        table.sortDescriptors = [visit?.sort ?? table.tableColumns[0].sortDescriptorPrototype!]
        table.delegate = table
        table.dataSource = table
        table.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        scroll.documentView = table
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? BrowserTable)?.rememberPosition()
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? BrowserTable else { return }
        table.isEnabled = enabled
        if let first = table.tableColumns.first, first.title != ui("名称", "Name") {
            for (column, title) in zip(table.tableColumns, [ui("名称", "Name"), ui("大小", "Size"), ui("种类", "Kind")]) {
                column.title = title
            }
            table.reloadData()
        }
        table.update(self)
        (scroll as? BrowserScrollView)?.onNavigate = self.navigateHistory
    }
}

// Navigation is handled by the document's scroll view, so vertical scrolling
// keeps the same responder and keyboard selection.
private final class BrowserScrollView: NSScrollView {
    var onNavigate: (Int) -> Void = { _ in }
    private var horizontalTravel: CGFloat = 0
    private var swipeTriggered = false

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard event.hasPreciseScrollingDeltas,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              event.momentumPhase.isEmpty else { return }
        if event.phase == .began { horizontalTravel = 0; swipeTriggered = false }
        if event.phase == .changed || event.phase == .began {
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            guard abs(dx) > abs(dy) * 1.35 else { return }
            horizontalTravel += dx
            if !swipeTriggered && abs(horizontalTravel) >= 95 {
                swipeTriggered = true
                onNavigate(horizontalTravel > 0 ? -1 : 1)
            }
        }
        if event.phase == .ended || event.phase == .cancelled { horizontalTravel = 0 }
    }
}

private final class BrowserHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor(Ink(dark: dark).paper).setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

private final class FileCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    let icon = NSImageView()
    let badge = NSImageView()
    private static let symbols = [
        "Desktop": "desktopcomputer", "Documents": "doc.text.fill", "Download": "arrow.down",
        "Downloads": "arrow.down", "Huawei Share": "antenna.radiowaves.left.and.right",
        "Sounds": "waveform", "Music": "music.note", "Pictures": "photo.fill", "Videos": "film"
    ]

    init(_ column: FileColumn) {
        super.init(frame: .zero)
        identifier = .init(column.rawValue)
        textField = label
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: column == .name ? 13 : 12)
        label.textColor = column == .name ? .labelColor : .secondaryLabelColor
        label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        addSubview(label)
        if column == .name {
            imageView = icon
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            badge.contentTintColor = NSColor.black.withAlphaComponent(0.34)
            icon.addSubview(badge)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let start: CGFloat = imageView == nil ? 0 : 34
        label.frame = NSRect(x: start, y: floor(bounds.midY - 9), width: max(0, bounds.width - start), height: 18)
        icon.frame = NSRect(x: 0, y: bounds.midY - 12, width: 24, height: 24)
        badge.frame = NSRect(x: 6, y: 5, width: 12, height: 10)
    }

    func display(_ item: PhoneFile, in column: FileColumn) {
        switch column {
        case .name:
            icon.image = NSWorkspace.shared.icon(for: item.contentType)
            badge.image = item.directory ? Self.symbols[item.name].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } : nil
            label.stringValue = item.name
        case .size:
            label.stringValue = item.directory ? "—" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        case .kind: label.stringValue = item.kind
        }
        toolTip = label.stringValue
    }
}

struct FileMoveFeedback: Equatable {
    let id = UUID()
    let destination: String
}

// Apply a bounded insert/delete animation only when surviving rows are unchanged.
// Renames, sort changes and large searches can always fall back to reloadData().
struct FileRowChanges {
    let removed, inserted: IndexSet

    init?(from old: [PhoneFile], to new: [PhoneFile]) {
        guard max(old.count, new.count) <= 4000, abs(old.count - new.count) <= 80 else { return nil }
        let oldSet = Set(old.map(\.id)), newSet = Set(new.map(\.id))
        guard oldSet.count == old.count, newSet.count == new.count else { return nil }
        let count = oldSet.symmetricDifference(newSet).count
        guard (1...80).contains(count),
              old.filter({ newSet.contains($0.id) }) == new.filter({ oldSet.contains($0.id) }) else { return nil }
        removed = IndexSet(old.indices.filter { !newSet.contains(old[$0].id) })
        inserted = IndexSet(new.indices.filter { !oldSet.contains(new[$0].id) })
    }
}

private final class SpringRing: NSView {
    private let track = CAShapeLayer()
    private let progress = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let circle = CGPath(ellipseIn: CGRect(x: 2, y: 2, width: 12, height: 12), transform: nil)
        for shape in [track, progress] {
            shape.path = circle
            shape.fillColor = nil
            shape.lineWidth = 2
            layer?.addSublayer(shape)
        }
        track.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
        progress.strokeColor = NSColor.controlAccentColor.cgColor
        progress.strokeEnd = 0
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func start() {
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = 0.75
        fill.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        progress.strokeEnd = 1
        progress.add(fill, forKey: "springLoad")
    }
}

final class BrowserTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private var page: FileTable?
    private var rows: [PhoneFile] = []
    private var restoring = false
    private var draggingFiles: FileMove?
    private static weak var dragSource: BrowserTable?
    static var activeDrag: FileMove? { dragSource?.draggingFiles }
    private var spring: Task<Void, Never>?
    private var hovered: String?
    private var springExit: Task<Void, Never>?
    private var springIndicator: SpringRing?
    private var lastMoveFeedback: UUID?

    private var animates: Bool { page?.motionActive == true && page?.reduceMotion == false && window != nil }

    private func clearSpringIndicator() {
        springIndicator?.removeFromSuperview()
        springIndicator = nil
    }

    private func springLoad(_ target: PhoneFile?) {
        guard let page, (canChange || (canQueue && draggingFiles == nil)), let target else {
            spring?.cancel()
            spring = nil
            hovered = nil
            clearSpringIndicator()
            return
        }
        guard hovered != target.name else { return }
        spring?.cancel()
        clearSpringIndicator()
        hovered = target.name
        if animates, let row = rows.firstIndex(of: target),
           let view = rowView(atRow: row, makeIfNecessary: false) {
            let ring = SpringRing(frame: NSRect(x: max(0, view.bounds.maxX - 22),
                                                y: view.bounds.midY - 8, width: 16, height: 16))
            ring.autoresizingMask = [.minXMargin, .minYMargin, .maxYMargin]
            view.addSubview(ring)
            ring.start()
            springIndicator = ring
        }
        let session = page.session, location = page.location
        spring = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self,
                  self.canChange || (self.canQueue && self.draggingFiles == nil),
                  let current = self.page,
                  current.session == session, current.location == location, self.hovered == target.name,
                  self.rows.contains(target), self.window != nil else { return }
            self.springLoad(nil)
            self.rememberPosition()
            current.springNavigate(target, self.enclosingScrollView?.contentView.bounds.minY ?? 0)
        }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        springLoad(nil)
        scheduleSpringRestore()
        super.draggingExited(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        springExit?.cancel()
        springExit = nil
        return super.draggingEntered(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        springLoad(nil)
        springExit?.cancel()
        springExit = nil
        page?.springRestore()
        super.draggingEnded(sender)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { springLoad(nil) }
    }
    private func scheduleSpringRestore() {
        springExit?.cancel()
        springExit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { self?.page?.springRestore() }
        }
    }
    private var renameField: NSTextField?
    private var renaming: PhoneFile?
    private var renameError: NSTextField?
    var fileBoard: NSPasteboard = .general
    private(set) var finderCopy: Task<Void, Never>?
    private static var clipboard: (board: NSPasteboard.Name, move: FileMove, cut: Bool, change: Int)?

    private var canChange: Bool { isEnabled && page?.busy != true }
    private var canQueue: Bool { isEnabled && page?.queueReady == true }

    func rememberPosition() {
        guard let page, let visit = page.visit, let scroll = enclosingScrollView, !rows.isEmpty else { return }
        visit.location = page.location
        visit.scrollY = scroll.contentView.bounds.minY
        visit.sort = sortDescriptors.first
    }

    private var ownsClipboard: Bool {
        Self.clipboard?.board == fileBoard.name && Self.clipboard?.change == fileBoard.changeCount
    }

    private var pendingMove: FileMove? {
        guard ownsClipboard, let page, let entry = Self.clipboard,
              entry.move.allows(page.folder, session: page.session) else { return nil }
        return entry.move
    }

    private func remember(cut: Bool) {
        guard canChange, let page, !chosen.isEmpty else { return }
        let board = fileBoard
        board.clearContents()
        // Keep phone paths in memory only. A pasteboard writer cannot supply a source path.
        board.setString(UUID().uuidString, forType: .init("com.taylorchyi.screenmoor.move"))
        let source = FileMove(session: page.session, folder: page.folder, files: chosen)
        let change = board.changeCount
        Self.clipboard = (board.name, source, cut, change)
        guard !cut else { return }
        // Finder needs local file URLs. Keep the phone selection for on-device paste and move.
        finderCopy = Task { [send = page.send, notice = page.copyNotice] in
            do {
                try await FinderClipboard.copy(source.files, board: board, change: change) { _, file, url in
                    try await send(file, url)
                }
                Self.clipboard?.change = board.changeCount
                let count = source.files.count
                notice(ui("已复制 \(count) 项，可在访达按 ⌘V 粘贴", "Copied \(count). Press ⌘V in Finder to paste."))
            } catch {
                if board.changeCount == change { notice(error.localizedDescription) }
            }
        }
    }

    @objc func cut(_ sender: Any?) { remember(cut: true) }
    @objc func copy(_ sender: Any?) { remember(cut: false) }

    private func moveHere() {
        guard canChange, let page, let source = pendingMove else { return }
        fileBoard.clearContents()
        Self.clipboard = nil
        page.edit(.move(source.files, from: source.folder, to: page.folder))
    }

    private func requestDelete() {
        guard canChange, !chosen.isEmpty, !chosen.contains(where: \.directory) else { return }
        page?.edit(.delete(chosen))
    }

    func beginRename() {
        guard canChange, chosen.count == 1, let file = chosen.first, let window else { return }
        scrollRowToVisible(selectedRow)
        guard let cell = view(atColumn: 0, row: selectedRow, makeIfNecessary: true) as? FileCell else { return }
        cell.layoutSubtreeIfNeeded()
        let field = NSTextField(string: file.name)
        field.frame = NSRect(x: cell.label.frame.minX - 3, y: 11,
                             width: cell.label.frame.width + 6, height: 18)
        field.font = cell.label.font
        field.wantsLayer = true
        field.usesSingleLineMode = true
        field.autoresizingMask = [.width]
        field.delegate = self
        renaming = file
        renameField = field
        cell.addSubview(field)
        if animates {
            field.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                field.animator().alphaValue = 1
            }
        }
        let explanation = NSTextField(labelWithString: "")
        explanation.font = .systemFont(ofSize: 10)
        explanation.textColor = .systemRed
        explanation.frame = NSRect(x: field.frame.minX + 2, y: 0, width: field.frame.width - 2, height: 12)
        cell.addSubview(explanation)
        renameError = explanation
        window.makeFirstResponder(field)
        let stem = file.directory ? file.name : (file.name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: stem.utf16.count)
    }

    private func endRename(commit: Bool) {
        guard let field = renameField, let file = renaming else { return }
        if commit, let issue = page?.nameError(file, field.stringValue) {
            showRenameError(issue)
            return
        }
        renameField = nil
        renaming = nil
        renameError?.removeFromSuperview()
        renameError = nil
        field.delegate = nil
        let name = field.stringValue
        if animates {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                field.animator().alphaValue = 0
            } completionHandler: {
                field.removeFromSuperview()
            }
        } else { field.removeFromSuperview() }
        if commit, canChange, name != file.name { page?.edit(.rename(file, name)) }
    }

    private func showRenameError(_ issue: String?) {
        renameError?.stringValue = issue ?? ""
        renameField?.toolTip = issue
        renameField?.layer?.borderWidth = issue == nil ? 0 : 1
        renameField?.layer?.borderColor = issue == nil ? nil : NSColor.systemRed.cgColor
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = renameField, notification.object as? NSTextField === field,
              let file = renaming else { return }
        showRenameError(page?.nameError(file, field.stringValue))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === renameField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endRename(commit: false)
            window?.makeFirstResponder(self)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endRename(commit: true)
            if renameField == nil { window?.makeFirstResponder(self) }
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === renameField else {
            return
        }
        let movement = notification.userInfo?["NSTextMovement"] as? Int
        endRename(commit: movement != NSTextMovement.cancel.rawValue)
        if renameField != nil, let field = renameField {
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.renameField === field else { return }
                self.window?.makeFirstResponder(field)
            }
        } else if movement == NSTextMovement.return.rawValue || movement == NSTextMovement.cancel.rawValue {
            window?.makeFirstResponder(self)
        }
    }

    func update(_ next: FileTable, resort: Bool = false) {
        let previous = page
        let restoringVisit = (page == nil || rows.isEmpty || next.visit?.restorePending == true)
            && next.visit?.location == next.location
        let navigated = page?.location != next.location
        let folderNavigated = previous?.folder != next.folder
        if folderNavigated && page != nil && !restoringVisit { next.visit?.location = "" }
        let reload = resort || navigated || page?.files != next.files
        if reload || !isEnabled || page?.session != next.session { endRename(commit: false); springLoad(nil) }
        if next.busy && (!next.queueReady || draggingFiles != nil) { springLoad(nil) }
        if !next.motionActive || next.reduceMotion { clearSpringIndicator() }
        page = next
        restoring = true
        defer { restoring = false }
        if reload {
            let sort = sortDescriptors.first
            let field = FileColumn(rawValue: sort?.key ?? "") ?? .name
            let updated = field.sorted(next.files, ascending: sort?.ascending ?? true)
            let stableFolder = previous?.folder == next.folder && previous?.session == next.session
            if animates, stableFolder, !resort, let changes = FileRowChanges(from: rows, to: updated) {
                let clip = enclosingScrollView?.contentView
                let top = clip.map { row(at: NSPoint(x: 1, y: $0.bounds.minY + 1)) } ?? -1
                let anchor = rows.indices.contains(top) ? rows[top].id : nil
                let inset = top >= 0 ? (clip?.bounds.minY ?? 0) - rect(ofRow: top).minY : 0
                beginUpdates()
                rows = updated
                removeRows(at: changes.removed, withAnimation: .slideUp)
                insertRows(at: changes.inserted, withAnimation: .effectFade)
                endUpdates()
                if let clip, let anchor, let row = rows.firstIndex(where: { $0.id == anchor }) {
                    var rect = clip.bounds
                    rect.origin.y = self.rect(ofRow: row).minY + inset
                    clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                    enclosingScrollView?.reflectScrolledClipView(clip)
                }
            } else {
                rows = updated
                reloadData()
            }
            usesAlternatingRowBackgroundColors = !rows.isEmpty
        }
        let wanted = IndexSet(rows.indices.filter { next.selection.contains(rows[$0].id) })
        if selectedRowIndexes != wanted { selectRowIndexes(wanted, byExtendingSelection: false) }
        if restoringVisit, let visit = next.visit, !rows.isEmpty, let scroll = enclosingScrollView {
            let y = visit.scrollY
            visit.restorePending = false
            DispatchQueue.main.async { [weak self, weak scroll] in
                guard let self, let scroll, page?.location == visit.location,
                      page?.visit === visit else { return }
                let clip = scroll.contentView
                var rect = clip.bounds
                rect.origin.y = y
                clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                scroll.reflectScrolledClipView(clip)
            }
        } else if reload, let first = wanted.first, folderNavigated { scrollRowToVisible(first) }
        else if folderNavigated && !rows.isEmpty { scrollRowToVisible(0) }
        if let feedback = next.moveFeedback, feedback.id != lastMoveFeedback {
            lastMoveFeedback = feedback.id
            let parent = (feedback.destination as NSString).deletingLastPathComponent
            let name = (feedback.destination as NSString).lastPathComponent
            if animates, next.folder == parent,
               let row = rows.firstIndex(where: { $0.directory && $0.name == name }),
               let view = rowView(atRow: row, makeIfNecessary: false) {
                view.wantsLayer = true
                let bounce = CAKeyframeAnimation(keyPath: "transform.scale")
                bounce.values = [1, 1.045, 0.985, 1]
                bounce.keyTimes = [0, 0.32, 0.67, 1]
                bounce.duration = 0.28
                view.layer?.add(bounce, forKey: "moveDestination")
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let field = FileColumn(rawValue: column.identifier.rawValue) else { return nil }
        let cell = makeView(withIdentifier: column.identifier, owner: nil) as? FileCell ?? FileCell(field)
        cell.display(rows[row], in: field)
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int) -> String? {
        rows[row].name
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        if let page {
            page.visit?.sort = sortDescriptors.first
            update(page, resort: true)
        }
    }

    private var chosen: [PhoneFile] { selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !restoring { page?.selection = Set(chosen.map(\.id)) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            let index = row(at: convert(event.locationInWindow, from: nil))
            guard rows.indices.contains(index) else { return }
            selectRowIndexes([index], byExtendingSelection: false)
            open(rows[index])
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, let page else { return }
        // The SwiftUI anchor covers the scroll view, including its header.
        let anchor = enclosingScrollView ?? self
        let point = anchor.convert(event.locationInWindow, from: nil)
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index < 0 { deselectAll(nil) }
        else if !isRowSelected(index) { selectRowIndexes([index], byExtendingSelection: false) }
        let selection = chosen
        let session = page.session, location = page.location
        let items = fileChoices(page).map { choice in
            MenuChoice(title: choice.title, icon: choice.icon, destructive: choice.destructive) { [weak self] in
                guard let self, isEnabled, self.page?.session == session,
                      self.page?.location == location, chosen == selection else { return }
                choice.perform()
            }
        }
        guard !items.isEmpty else { return }
        let divider = items.firstIndex(where: \.destructive) ?? 0
        page.showMenu(WorkspaceMenu(title: ui("文件", "Files"), width: 264, items: items,
                                    pinnedCount: divider, point: point))
    }

    private func open(_ file: PhoneFile) {
        if file.directory { page?.activate(file) }
        else { page?.quickLook(file) }
    }

    @objc private func openSelected() {
        if isEnabled, numberOfSelectedRows == 1, rows.indices.contains(selectedRow) {
            open(rows[selectedRow])
        }
    }

    @objc private func saveSelected() {
        if canQueue { page?.save(chosen) }
    }

    private func fileChoices(_ page: FileTable) -> [MenuChoice] {
        var items: [MenuChoice] = []
        if chosen.count == 1, let file = chosen.first {
            if file.directory || (file.canOpenOnMac && !page.busy) {
                let title = file.directory ? ui("打开", "Open") : ui("存到下载并打开", "Save to Downloads and Open")
                items.append(MenuChoice(title: title, icon: file.directory ? "folder" : "arrow.up.forward.app") {
                    [weak self] in self?.page?.activate(file)
                })
            }
            if file.directory, let pin = page.pin {
                items.append(MenuChoice(title: ui("添加到侧栏", "Add to Sidebar"), icon: "star") { pin(file) })
            }
            if !file.directory {
                items.append(MenuChoice(title: ui("快速查看", "Quick Look"), icon: "eye") {
                    [weak self] in self?.page?.quickLook(file)
                })
            }
        }
        if !chosen.isEmpty && !chosen.contains(where: \.directory) && canQueue {
            items.append(MenuChoice(title: ui("存到 Mac…", "Save to Mac…"), icon: "square.and.arrow.down") {
                [weak self] in self?.saveSelected()
            })
        }
        if page.busy { return items }
        if chosen.count == 1 {
            items.append(MenuChoice(title: ui("重命名", "Rename"), icon: "pencil") { [weak self] in self?.beginRename() })
        }
        if !chosen.isEmpty {
            items.append(MenuChoice(title: ui("剪切", "Cut"), icon: "scissors") { [weak self] in self?.cut(nil) })
        }
        if pendingMove != nil {
            items.append(MenuChoice(title: ui("将项目移到此处", "Move Items Here"), icon: "folder") { [weak self] in self?.moveHere() })
        }
        items.append(MenuChoice(title: ui("新建文件夹…", "New Folder…"), icon: "folder.badge.plus", perform: page.newFolder))
        if !chosen.isEmpty && !chosen.contains(where: \.directory) {
            items.append(MenuChoice(title: ui("从手机删除…", "Delete from Phone…"), icon: "trash", destructive: true) { [weak self] in self?.requestDelete() })
        }
        return items
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            switch event.keyCode {
            case 36, 76: beginRename(); return
            case 49:
                if !event.isARepeat, chosen.count == 1, let file = chosen.first, !file.directory { page?.quickLook(file) }
                return
            case 53: page?.cancel(); deselectAll(nil); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEnabled, window?.firstResponder === self {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags == .command && event.keyCode == 51 {
                if !event.isARepeat { requestDelete() }
                return true
            }
            if handleClipboard(event) { return true }
        }
        if isEnabled, window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.keyCode == 125 || event.keyCode == 126 || event.charactersIgnoringModifiers == "o" {
            if event.keyCode == 126 { page?.up() } else { openSelected() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canChange, let page else { return nil }
        let file = rows[row], send = page.send
        return PhoneFilePromise(file) { url in try await send(file, url) }.provider()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes indexes: IndexSet) {
        guard let page else { return }
        Self.dragSource = self
        draggingFiles = FileMove(session: page.session, folder: page.folder, files: indexes.map { rows[$0] })
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        springLoad(nil)
        if Self.dragSource === self { Self.dragSource = nil }
        draggingFiles = nil
    }

    private func localMove(_ row: Int?) -> FileEdit? {
        guard canChange, let page, let source = draggingFiles else { return nil }
        var path = page.folder
        if let row, let target = destination(row) {
            path = path.isEmpty ? target.name : path + "/" + target.name
        }
        guard source.allows(path, session: page.session) else { return nil }
        return .move(source.files, from: source.folder, to: path)
    }

    private func destination(_ index: Int) -> PhoneFile? {
        rows.indices.contains(index) && rows[index].directory ? rows[index] : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingSource as? NSTableView === self {
            let target = operation == .on ? destination(row) : nil
            guard localMove(target == nil ? nil : row) != nil else { springLoad(nil); return [] }
            springLoad(target)
            setDropRow(target == nil ? -1 : row, dropOperation: .on)
            return .move
        }
        guard canQueue,
              info.draggingSourceOperationMask.contains(.copy),
              info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { springLoad(nil); return [] }
        let target = operation == .on ? destination(row) : nil
        springLoad(target)
        setDropRow(target == nil ? -1 : row, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        springLoad(nil)
        if info.draggingSource as? NSTableView === self {
            guard let edit = localMove(dropOperation == .on ? row : nil), let page else { return false }
            page.springCommit()
            page.edit(edit)
            return true
        }
        guard canQueue, let page,
              let urls = Self.fileURLs(info.draggingPasteboard) else { return false }
        page.springCommit()
        page.receive(urls, dropOperation == .on ? destination(row) : nil)
        return true
    }

    static func fileURLs(_ board: NSPasteboard) -> [URL]? {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy({ url in
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                  return (values?.isRegularFile == true || values?.isDirectory == true) && values?.isSymbolicLink == false
              }) else { return nil }
        return urls
    }

    func handleClipboard(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "c"): if !event.isARepeat { copy(nil) }
        case (.command, "v"): if !event.isARepeat { paste(nil) }
        case ([.command, .option], "v"): if !event.isARepeat { moveHere() }
        default: return false
        }
        return true
    }

    @objc func paste(_ sender: Any?) {
        guard let page else { return }
        if let source = pendingMove {
            guard canChange else { return }
            if Self.clipboard?.cut == true { moveHere() }
            else { page.edit(.copy(source.files, from: source.folder, to: page.folder)) }
        } else if canQueue, !ownsClipboard, let urls = Self.fileURLs(fileBoard) {
            page.receive(urls, nil)
        }
    }
}
