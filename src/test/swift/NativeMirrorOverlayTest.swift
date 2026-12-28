import AppKit
import Foundation

@main struct NativeMirrorOverlayTest {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let testDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenMoor-Overlay-Test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: testDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: testDirectory) }
        let image = testDirectory.appendingPathComponent("sample.HEIC")
        let document = testDirectory.appendingPathComponent("report.txt")
        let folder = testDirectory.appendingPathComponent("folder")
        let link = testDirectory.appendingPathComponent("link.HEIC")
        try Data([1]).write(to: image)
        try Data([2]).write(to: document)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)

        precondition(NativeMirrorOverlay.accepted([image, image]).count == 1)
        precondition(NativeMirrorOverlay.accepted([image, folder]).count == 2)
        precondition(NativeMirrorOverlay.accepted([image, link]).isEmpty)
        precondition(NativeMirrorOverlay.onlyImages([image]))
        precondition(!NativeMirrorOverlay.onlyImages([image, folder]))
        precondition(!NativeMirrorOverlay.onlyImages([image, document]))
        precondition(!NativeMirrorOverlay.onlyImages([]))
        precondition(!NativeMirrorOverlay.albumAt(49, width: 100))
        precondition(NativeMirrorOverlay.albumAt(50, width: 100))
        precondition(!NativeMirrorOverlay.albumAt(.nan, width: 100))
        precondition(NativeMirrorOverlay.validName("report 2.txt"))
        for name in ["", " ", ".hidden", "slash/name", "back\\name", "colon:name", "line\nbreak", String(repeating: "a", count: 256)] {
            precondition(!NativeMirrorOverlay.validName(name))
        }

        let overlay = NativeMirrorOverlay(frame: CGRect(x: 0, y: 0, width: 320, height: 600), english: false)
        overlay.layoutSubtreeIfNeeded()
        precondition(overlay.hitTest(NSPoint(x: 150, y: 250)) == nil)
        var decisions: [(Int64, String, Bool)] = []
        overlay.onConflictDecision = { decisions.append(($0, $1, $2)) }
        overlay.showConflict(token: 8, name: "report.txt", multiple: true)
        overlay.clearConflict(token: 7)
        _ = overlay.perform(NSSelectorFromString("keepConflict"))
        precondition(decisions.count == 1 && decisions[0].0 == 8 && decisions[0].1 == "keep" && !decisions[0].2)
        overlay.showConflict(token: 9, name: "report.txt", multiple: false)
        _ = overlay.perform(NSSelectorFromString("beginRename"))
        _ = overlay.perform(NSSelectorFromString("saveRenamed"))
        precondition(decisions.count == 2 && decisions[1].0 == 9 && decisions[1].1 == "name:report 2.txt")

        let ownedDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenMoor-Mirror", isDirectory: true)
        try FileManager.default.createDirectory(at: ownedDirectory, withIntermediateDirectories: true)
        let owned = ownedDirectory.appendingPathComponent("\(UUID().uuidString).png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4,
                                      bitsPerPixel: 32)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: owned)
        overlay.showScreenshot(owned)
        precondition(FileManager.default.fileExists(atPath: owned.path))
        overlay.dispose()
        precondition(!FileManager.default.fileExists(atPath: owned.path))
        print("NativeMirrorOverlayTest passed")
    }
}
