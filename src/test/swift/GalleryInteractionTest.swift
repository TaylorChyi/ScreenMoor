import AppKit
import Foundation

@MainActor func checkGalleryInteractions() async throws {
    let items = (0..<120).map { index in
        MediaAsset(album: index.isMultiple(of: 2) ? "Camera" : "Trip", name: "photo-\(index).jpg",
                   video: false, size: 1024, modified: Int64(1_760_000_000 - index))
    }
    var selection = GallerySelection()
    let camera = items.filter { $0.album == "Camera" }
    selection.select(2)
    var selectedIDs: Set<String> = [camera[2].id]
    selection.restore(ids: selectedIDs, in: items.filter { $0.album == "Trip" })
    precondition(selection.indices.isEmpty)
    let trip = items.filter { $0.album == "Trip" }
    selection.select(3, modifiers: .command)
    selectedIDs.insert(trip[3].id)
    selection.restore(ids: selectedIDs, in: items)
    precondition(selection.indices.count == 2)
    precondition(items.filter { selectedIDs.contains($0.id) }.count == 2)
    let group = selection
    selection.select(5)
    selection.updatePicks(&selectedIDs, replacing: group, in: items)
    precondition(selectedIDs == [items[5].id])
    group.updatePicks(&selectedIDs, replacing: selection, in: items)
    selection = group
    precondition(selectedIDs == [trip[3].id, camera[2].id])
    let newIndex = items.filter { $0.id != camera[2].id }
    selectedIDs.formIntersection(Set(newIndex.map(\.id)))
    selection.restore(ids: selectedIDs, in: newIndex)
    precondition(selectedIDs == Set([trip[3].id]) && selection.indices.count == 1)
    selectedIDs.formIntersection(Set<String>())
    selection.restore(ids: selectedIDs, in: [])
    precondition(selectedIDs.isEmpty && selection.indices.isEmpty)

    let layout = GalleryLayout(width: 610, count: items.count, ratios: [:])
    let box = layout.frames[12].insetBy(dx: 8, dy: 8)
    precondition(layout.indices(in: box).contains(12))
    precondition(!layout.indices(in: box).contains(0))
    precondition(layout.indices(in: .zero).isEmpty)
    let visit = GalleryVisit()
    visit.selectedIDs = [trip[3].id]
    visit.lastPreviewID = items[24].id
    visit.needsValidation = true
    precondition(visit.needsValidation && visit.selectedIDs.count == 1)
    print("Cross-album selection, rectangle hit test and reconnection state PASS")
}
