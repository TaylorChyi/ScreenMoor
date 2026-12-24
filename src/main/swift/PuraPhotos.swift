// macOS PhotoKit bridge. Only a manifest, then one staged original per line, over private pipes.
import Foundation
import Photos
import CryptoKit

struct Candidate: Decodable { let name: String; let size: Int }
struct Work: Decodable {
    let path: String
    let video: Bool
    let digest: String
}
func reply(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}
func read<T: Decodable>(_ type: T.Type) -> T? {
    guard let input = readLine() else { return nil }
    return try? JSONDecoder().decode(type, from: Data(input.utf8))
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
        album = Library.collection()
        collect(sizes: Set(files.map { $0.size }), names: Set(files.map { $0.name }), progress: true)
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
    guard let manifest = read([Candidate].self) else { return }
    if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
        reply("undetermined")
        guard read(Bool.self) == true else { return }
        reply("authorizing")
        let answer = DispatchSemaphore(value: 0)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in answer.signal() }
        answer.wait()
    } else {
        reply("determined")
    }
    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { reply("denied"); return }
    if manifest.isEmpty { reply(Library.counts()); return }
    reply("indexing")
    let library = Library(manifest)
    reply("ready")
    while let item = read(Work.self) {
        autoreleasepool { reply(item.path.isEmpty ? Library.counts() : library.receive(item)) }
    }
}
@main
struct PuraPhotos {
    static func main() {
        DispatchQueue.global(qos: .utility).async { run(); exit(0) }
        dispatchMain()
    }
}
