import AppKit

@MainActor func checkFileInteractions() async throws {
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: "FileInteractionTest", code: 1,
                                       userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    var history = FileHistory()
    history.open("Download")
    history.current.query = "photo"
    history.current.selection = ["a.jpg"]
    let origin = history
    history.open("Download/Archive")
    history.open("Download/Archive/Old")
    history = origin
    try expect(history.current.folder == "Download", "Cancelled spring navigation should restore the folder")
    try expect(history.current.query == "photo" && history.current.selection == ["a.jpg"],
               "Cancelled spring navigation should restore query and selection")
    history.back()
    try expect(history.current.folder.isEmpty, "Restored back history should remain usable")
    history.forward()
    try expect(history.current.folder == "Download", "Restored forward history should remain usable")

    let entries = [PhoneFile(name: "c.jpg", directory: false, size: 10),
                   PhoneFile(name: "a.jpg", directory: false, size: 10),
                   PhoneFile(name: "b.mp4", directory: false, size: 10),
                   PhoneFile(name: "d.jpg", directory: false, size: FilePreview.limit + 1),
                   PhoneFile(name: "z", directory: true, size: 0)]
    let listing = FileListing(entries, matching: "")
    let ascending = NSSortDescriptor(key: FileColumn.name.rawValue, ascending: true)
    let descending = NSSortDescriptor(key: FileColumn.name.rawValue, ascending: false)
    try expect(listing.previewNeighbor(after: entries[1], direction: 1, sort: ascending)?.name == "c.jpg",
               "Preview navigation should skip stream-only and oversized files")
    try expect(listing.previewNeighbor(after: entries[0], direction: 1, sort: ascending) == nil,
               "Preview navigation should stop at the last eligible file")
    try expect(listing.previewNeighbor(after: entries[0], direction: 1, sort: descending)?.name == "a.jpg",
               "Preview navigation should follow descending table order")
    try expect(listing.previewNeighbor(after: entries[0], direction: 0, sort: ascending) == nil,
               "Preview navigation should reject unknown directions")
}
