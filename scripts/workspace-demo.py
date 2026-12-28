#!/usr/bin/env python3
"""Build-only localization and fake backend for private-data-free product captures."""
from pathlib import Path
import sys

language = sys.argv[1]
assert language in ("zh", "en")
root = Path('target/workspace-demo') / language
root.mkdir(parents=True, exist_ok=True)
source = Path('src/main/swift')

for name in ('DesktopModel', 'WorkspaceView', 'PhoneBrowser', 'FileTable'):
    text = (source / f'{name}.swift').read_text()
    if name == 'DesktopModel':
        old = 'try? await query(Request(op: developer ? "developer-metrics" : "metrics"))'
        assert text.count(old) == 1
        text = text.replace(old, 'DemoData.metrics')
        start = text.index('    func gallery(showSnapshot:')
        end = text.index('\n    func files(', start)
        text = text[:start] + '    func gallery(showSnapshot: ([MediaAsset]) -> Void) async throws -> [MediaAsset] { DemoData.assets }' + text[end:]
        old = 'func files(_ folder: String) async throws -> [PhoneFile] { try await query(Request(op: "files", folder: folder)) }'
        assert text.count(old) == 1
        text = text.replace(old, 'func files(_ folder: String) async throws -> [PhoneFile] { folder.isEmpty ? DemoData.files : [] }')
        start = text.index('    func preview(_ asset: MediaAsset, edge: Int) async throws -> NSImage {')
        end = text.index('\n    func copyToFinder(', start)
        text = text[:start] + '''    func preview(_ asset: MediaAsset, edge: Int) async throws -> NSImage {
        let index = asset.name == "usb-cat.png" ? 1 : asset.name == "cat-portrait.png" ? 2 : 3
        let candidate = "target/cat-frames/\\(index).png"
        let fallback = "docs/media/usb-cat.png"
        guard let image = NSImage(contentsOfFile: FileManager.default.fileExists(atPath: candidate) ? candidate : fallback) else { throw DesktopError("Demo image missing") }
        return image
    }
''' + text[end:]
    if name == 'PhoneBrowser':
        # A hidden NSHostingView does not reliably start GalleryTile.task.
        # The capture primes the same PreviewStore used by the visible app.
        tile_image = '            if let image {\n                GeometryReader { rect in\n                    Image(nsImage: image)'
        assert text.count(tile_image) == 1
        text = text.replace(tile_image, '            if let image = image ?? model.previews.tile(for: asset) {\n                GeometryReader { rect in\n                    Image(nsImage: image)')
        gallery_ready = '            display(result)\n            visit.needsValidation = false'
        assert text.count(gallery_ready) == 1
        text = text.replace(gallery_ready, gallery_ready + """
            if DemoData.selected, let first = filtered.first {
                selection.select(0)
                selectedIDs.insert(first.id)
            }
            if let name = DemoData.openAlbum { album = name; showAlbums() }""")
        file_selection = r'            history.current.selection.formIntersection(contents.map(\.id))'
        assert text.count(file_selection) == 1
        text = text.replace(file_selection, '            history.current.selection = DemoData.fileSelected ? ["Trip.pdf"] : []')
    (root / f'{name}.swift').write_text(text)

(root / 'DemoData.swift').write_text('''import AppKit
@MainActor enum DemoData {
    static let metrics = DeviceMetrics(batteryPercent: 82, chargingStatus: 1, temperatureTenths: 294,
        storageTotalKiB: 240000000, storageUsedKiB: 90000000, storageFreeKiB: 149000000,
        memoryTotalKiB: 11718750, memoryAvailableKiB: 5300000, width: 1260, height: 2720, refreshRate: 120,
        systemVersion: "6.0.0", uptimeMinutes: 523)
    static var selected = false
    static var openAlbum: String?
    static var fileUploaded = false
    static var fileSelected = false
    static var files: [PhoneFile] {
        var items = ["Documents", "Download"].map { PhoneFile(name: $0, directory: true, size: 0) }
        if fileUploaded { items.append(PhoneFile(name: "Trip.pdf", directory: false, size: 43521)) }
        return items
    }
    static var assets: [MediaAsset] = [
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "usb-cat.png", video: false, size: 846152, modified: 1766505600),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-portrait.png", video: false, size: 502210, modified: 1766419200),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-closeup.png", video: false, size: 733422, modified: 1766332800),
        MediaAsset(album: "''' + ('华为手机' if language == 'zh' else 'Huawei Phone') + '''", name: "cat-clip.mp4", video: true, size: 3241554, modified: 1766246400),
    ]
}
''')
