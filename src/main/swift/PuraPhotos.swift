// macOS PhotoKit bridge. Only a manifest, then one staged original per line, over private pipes.
import Foundation
import Photos
import CryptoKit
import Darwin

struct Candidate: Decodable { let name: String; let size: Int }
private struct ManifestMessage: Decodable {
    let manifest: String
    let items: [Candidate]?
}
struct Work: Decodable {
    let path: String
    let video: Bool
    let digest: String
}
func reply(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}
/// One bounded line at a time. The legacy first manifest may be larger than a streamed chunk.
private final class InputLines {
    private var pending = Data()

    func readLine(maxBytes: Int) -> String? {
        while true {
            if let newline = pending.firstIndex(of: 10) {
                guard newline <= maxBytes else { return nil }
                let line = pending.prefix(upTo: newline)
                pending.removeSubrange(...newline)
                return String(data: line, encoding: .utf8)
            }
            guard pending.count <= maxBytes else { return nil }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
            if count < 0 { if errno == EINTR { continue }; return nil }
            if count == 0 { return nil }
            pending.append(contentsOf: chunk.prefix(count))
        }
    }
}

private func read<T: Decodable>(_ type: T.Type, from inputLines: InputLines) -> T? {
    guard let input = inputLines.readLine(maxBytes: 4 * 1024 * 1024) else { return nil }
    return try? JSONDecoder().decode(type, from: Data(input.utf8))
}

private func manifest(from inputLines: InputLines) -> (sizes: Set<Int>, names: Set<String>, empty: Bool)? {
    let decoder = JSONDecoder()
    guard let first = inputLines.readLine(maxBytes: 64 * 1024 * 1024) else { return nil }
    if let legacy = try? decoder.decode([Candidate].self, from: Data(first.utf8)) {
        return (Set(legacy.map(\.size)), Set(legacy.map(\.name)), legacy.isEmpty)
    }
    guard let start = try? decoder.decode(ManifestMessage.self, from: Data(first.utf8)),
          start.manifest == "begin", start.items == nil else { return nil }
    var sizes = Set<Int>()
    var names = Set<String>()
    var bytes = 0
    var count = 0
    while let line = inputLines.readLine(maxBytes: 4 * 1024 * 1024),
          let message = try? decoder.decode(ManifestMessage.self, from: Data(line.utf8)) {
        if message.manifest == "end", message.items == nil { return (sizes, names, count == 0) }
        guard message.manifest == "chunk", let items = message.items,
              !items.isEmpty, items.count <= 4096, count <= 1_000_000 - items.count else { return nil }
        for item in items {
            guard item.size > 0, !item.name.isEmpty, item.name.utf8.count <= 1024 else { return nil }
            sizes.insert(item.size)
            if names.insert(item.name).inserted { bytes += item.name.utf8.count }
            guard bytes <= 64 * 1024 * 1024 else { return nil }
        }
        count += items.count
    }
    return nil
}

// Compare only local original resources. No iCloud downloads, no export of library data.
func digest(_ resource: PHAssetResource) -> String? {
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = false
    var hash = SHA256()
    var result: String?
    let finished = DispatchSemaphore(value: 0)
    let manager = PHAssetResourceManager.default()
    let id = manager.requestData(for: resource, options: options, dataReceivedHandler: {
        hash.update(data: $0)
    }, completionHandler: { error in
        if error == nil { result = hash.finalize().map { String(format: "%02x", $0) }.joined() }
        finished.signal()
    })
    guard finished.wait(timeout: .now() + 90) == .success else {
        manager.cancelDataRequest(id)
        return nil
    }
    return result
}

final class Library {
    static let albumName = "华为手机"
    private var album: PHAssetCollection?
    private var indexedSizes = Set<Int>()
    private var bySize = [Int: [PHAssetResource]]()
    private var byName = [String: [PHAssetResource]]()
    private var processed = Set<String>()
    private var verified = Set<String>()
    private lazy var previews = PreviewProofs()

    static func collection() -> PHAssetCollection? {
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var match: PHAssetCollection?
        albums.enumerateObjects { album, _, stop in
            if album.localizedTitle == Library.albumName { match = album; stop.pointee = true }
        }
        return match
    }

    static func counts() -> String {
        guard let album = collection() else { return "no-album" }
        let assets = PHAsset.fetchAssets(in: album, options: nil)
        let pictures = assets.countOfAssets(with: .image)
        let videos = assets.countOfAssets(with: .video)
        return "album " + String(pictures) + " " + String(videos)
    }

    init(_ files: [Candidate]) {
        self.album = Library.collection()
        collect(sizes: Set(files.map { $0.size }), names: Set(files.map { $0.name }), progress: true)
    }

    init(sizes: Set<Int>, names: Set<String>) {
        album = Library.collection()
        collect(sizes: sizes, names: names, progress: true)
    }

    private func collect(sizes: Set<Int>, names: Set<String>, progress: Bool) {
        indexedSizes.formUnion(sizes)
        let assets = PHAsset.fetchAssets(with: nil)
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".puralink/photos")
        var index = SizeIndex(file: root.appendingPathComponent("resource-sizes.plist"))
        var live = Set<String>()
        var checkpoint = 5000
        assets.enumerateObjects { asset, position, _ in
            autoreleasepool {
                if progress && position % 1000 == 0 { reply("scan " + String(position) + " / " + String(assets.count)) }
                let key = asset.modificationDate.map { SizeIndex.key(asset.localIdentifier, $0) }
                if let key = key {
                    live.insert(key)
                    if index.canSkip(key, sizes) { return }
                }
                let originals = PHAssetResource.assetResources(for: asset).filter { $0.type == .photo || $0.type == .video }
                if let key = key {
                    index.update(key, originals.map { $0.dataSize })
                    // Geometric checkpoints keep total serialisation linear on a first scan.
                    if position >= checkpoint {
                        index.save()
                        checkpoint *= 2
                    }
                }
                for r in originals {
                    if let size = r.dataSize {
                        if sizes.contains(size) { self.bySize[size, default: []].append(r) }
                    } else if let filename = r.filename, names.contains(filename) {
                        self.byName[filename, default: []].append(r)
                    }
                }
            }
        }
        index.save(keeping: live)
    }

    func receive(_ item: Work) -> String {
        let file = URL(fileURLWithPath: item.path).standardizedFileURL
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".puralink/photos").standardizedFileURL
        guard file.deletingLastPathComponent().deletingLastPathComponent().path == root.path,
              file.resolvingSymlinksInPath().path == file.path,
              let attr = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              attr.isRegularFile == true, let size = attr.fileSize, size > 0 else { return "invalid" }
        let name = file.lastPathComponent
        if verified.contains(item.digest) { return "exists" }
        // A virtual gallery listing may report a stale length. Compare the verified byte count
        // with Apple originals too, even when that size was absent from the initial manifest.
        if !indexedSizes.contains(size) {
            collect(sizes: [size], names: [name], progress: false)
        }
        var unavailable = false
        for resource in (bySize[size] ?? []) + (byName[name] ?? []) {
            let key = resource.assetLocalIdentifier + "/" + String(resource.type.rawValue)
            if processed.contains(key) { continue }
            if let sha = digest(resource) {
                processed.insert(key)
                verified.insert(sha)
                if sha == item.digest { return "exists" }
            } else if resource.filename == name {
                // A likely duplicate whose original is only in iCloud. Retry on a later connection.
                unavailable = true
            }
        }
        if unavailable { return "deferred" }
        var collectionID: String?
        var assetID: String?
        do {
            try PHPhotoLibrary.shared().performChangesAndWait {
                let creation = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                options.originalFilename = name
                creation.addResource(with: item.video ? .video : .photo, fileURL: file, options: options)
                guard let asset = creation.placeholderForCreatedAsset else { return }
                assetID = asset.localIdentifier
                if let existing = self.album {
                    PHAssetCollectionChangeRequest(for: existing)?.addAssets([asset] as NSArray)
                } else {
                    let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: Library.albumName)
                    request.addAssets([asset] as NSArray)
                    collectionID = request.placeholderForCreatedAssetCollection.localIdentifier
                }
            }
            if let id = collectionID {
                album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
            }
            guard let id = assetID,
                  let imported = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return "unverified" }
            if !item.video, let date = imported.modificationDate {
                previews.remember(PreviewProofs.token(id, date, item.digest))
            }
            verified.insert(item.digest)
            return "added"
        } catch {
            let error = error as NSError
            return "failed-" + String(error.code)
        }
    }
}

func run() {
    let inputLines = InputLines()
    guard let list = manifest(from: inputLines) else { return }
    if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
        reply("undetermined")
        guard read(Bool.self, from: inputLines) == true else { return }
        reply("authorizing")
        let answer = DispatchSemaphore(value: 0)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in answer.signal() }
        answer.wait()
    } else {
        reply("determined")
    }
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { reply("denied"); return }
    if list.empty { reply(Library.counts()); return }
    reply("indexing")
    let library = Library(sizes: list.sizes, names: list.names)
    reply("ready")
    while let item = read(Work.self, from: inputLines) {
        autoreleasepool { reply(item.path.isEmpty ? Library.counts() : library.receive(item)) }
    }
}
@main
struct PuraPhotos {
    static func main() {
#if PHOTOS_PROTOCOL_TEST
        // Isolated parser check. This build never asks PhotoKit for a library or permission.
        if let list = manifest(from: InputLines()) {
            reply("manifest \(list.sizes.count) \(list.names.count) \(list.empty)")
        } else {
            reply("invalid")
        }
#else
        DispatchQueue.global(qos: .utility).async { run(); exit(0) }
        dispatchMain()
#endif
    }
}
