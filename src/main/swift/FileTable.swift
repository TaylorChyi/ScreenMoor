import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension PhoneFile {
    var contentType: UTType {
        if directory { return .folder }
        return UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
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
        let provider = NSFilePromiseProvider(fileType: type.conforms(to: .data) ? type.identifier : UTType.data.identifier,
                                             delegate: self)
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        file.name
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        Task { @MainActor in
            do { try await write(url); completionHandler(nil) }
            catch { completionHandler(error) }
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
    let presentMenu: (WorkspaceMenu) -> Void
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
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
        table.sortDescriptors = [table.tableColumns[0].sortDescriptorPrototype!]
        table.delegate = table
        table.dataSource = table
        table.target = table
        table.doubleAction = #selector(BrowserTable.doubleClick)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        scroll.documentView = table
        return scroll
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

final class BrowserTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private var page: FileTable?
    private var rows: [PhoneFile] = []
    private var restoring = false

    func update(_ next: FileTable, resort: Bool = false) {
        let navigated = page?.location != next.location
        let reload = resort || navigated || page?.files != next.files
        page = next
        restoring = true
        defer { restoring = false }
        if reload {
            let sort = sortDescriptors.first
            let field = FileColumn(rawValue: sort?.key ?? "") ?? .name
            rows = field.sorted(next.files, ascending: sort?.ascending ?? true)
            usesAlternatingRowBackgroundColors = !rows.isEmpty
            reloadData()
        }
        let wanted = IndexSet(rows.indices.filter { next.selection.contains(rows[$0].id) })
        if selectedRowIndexes != wanted { selectRowIndexes(wanted, byExtendingSelection: false) }
        if reload, let first = wanted.first { scrollRowToVisible(first) }
        else if navigated && !rows.isEmpty { scrollRowToVisible(0) }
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
        if let page { update(page, resort: true) }
    }

    private var chosen: [PhoneFile] { selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !restoring { page?.selection = Set(chosen.map(\.id)) }
    }

    @objc func doubleClick() {
        if isEnabled, rows.indices.contains(clickedRow) { page?.activate(rows[clickedRow]) }
    }

    @objc private func openSelected() {
        if isEnabled, numberOfSelectedRows == 1, rows.indices.contains(selectedRow) {
            page?.activate(rows[selectedRow])
        }
    }

    @objc private func saveSelected() {
        if isEnabled { page?.save(chosen) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isEnabled else { return nil }
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index < 0 { deselectAll(nil); return nil }
        if !isRowSelected(index) { selectRowIndexes([index], byExtendingSelection: false) }
        guard let scroll = enclosingScrollView, let page else { return nil }
        var items: [MenuChoice] = []
        if chosen.count == 1 {
            let directory = rows[index].directory
            items.append(MenuChoice(title: directory ? ui("打开", "Open") : ui("快速查看", "Quick Look"),
                                    icon: directory ? "folder" : "eye") { [weak self] in self?.openSelected() })
        }
        if !chosen.contains(where: \.directory) {
            items.append(MenuChoice(title: ui("存到 Mac…", "Save to Mac…"), icon: "square.and.arrow.down") {
                [weak self] in self?.saveSelected()
            })
        }
        if !items.isEmpty {
            var point = scroll.convert(event.locationInWindow, from: nil)
            if !scroll.isFlipped { point.y = scroll.bounds.height - point.y }
            page.presentMenu(WorkspaceMenu(title: ui("文件", "Files"), width: 190, items: items, point: point))
        }
        return nil
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            switch event.keyCode {
            case 36, 76: openSelected(); return
            case 49:
                if !event.isARepeat && chosen.first?.directory == false { openSelected() }
                return
            case 53: page?.cancel(); deselectAll(nil); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isEnabled, window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.keyCode == 125 || event.keyCode == 126 || event.charactersIgnoringModifiers == "o" {
            if event.keyCode == 126 { page?.up() } else { openSelected() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard isEnabled, let page, !rows[row].directory, !chosen.contains(where: \.directory) else { return nil }
        let file = rows[row], send = page.send
        return PhoneFilePromise(file) { url in try await send(file, url) }.provider()
    }

    private func destination(_ index: Int) -> PhoneFile? {
        rows.indices.contains(index) && rows[index].directory ? rows[index] : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard isEnabled, info.draggingSource as? NSTableView !== self,
              info.draggingSourceOperationMask.contains(.copy),
              info.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        else { return [] }
        setDropRow(operation == .on && destination(row) != nil ? row : -1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard isEnabled, info.draggingSource as? NSTableView !== self, let page,
              let urls = Self.fileURLs(info.draggingPasteboard) else { return false }
        page.receive(urls, dropOperation == .on ? destination(row) : nil)
        return true
    }

    static func fileURLs(_ board: NSPasteboard) -> [URL]? {
        guard let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty, urls.allSatisfy({ url in
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                  return values?.isRegularFile == true && values?.isSymbolicLink == false
              }) else { return nil }
        return urls
    }

    @objc func paste(_ sender: Any?) {
        if isEnabled, let urls = Self.fileURLs(.general) { page?.receive(urls, nil) }
    }
}
