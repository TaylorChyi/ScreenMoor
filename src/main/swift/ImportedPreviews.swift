import AppKit
import Photos

// Look only in ScreenMoor's album. No Photos permission prompts, cloud
// downloads, or global library scans from the browser.
protocol ImportedPreviewSource {
    func thumbnail(_ item: MediaAsset, edge: Int) async -> NSImage?
}

actor ImportedPreviews: ImportedPreviewSource {
    private var album: PHFetchResult<PHAsset>?
    private var searched = false
    private var next = 0
    private var byName: [String: (PHAsset, Int?)] = [:]
    private lazy var proofs = PreviewProofs()

    private func candidate(_ item: MediaAsset) -> PHAsset? {
        if !searched {
            searched = true
            let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            var match: PHAssetCollection?
            albums.enumerateObjects { collection, _, stop in
                if collection.localizedTitle == "华为手机" { match = collection; stop.pointee = true }
            }
            guard let collection = match else { return nil }
            let photos = PHFetchOptions()
            photos.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            photos.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            album = PHAsset.fetchAssets(in: collection, options: photos)
        }

        // Advance once through the album as tiles are requested. A missing
        // file should not block USB behind a long library enumeration.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(60))
        while byName[item.name] == nil, let album, next < album.count, ContinuousClock.now < deadline {
            let asset = album.object(at: next)
            next += 1
            autoreleasepool {
                guard let original = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }),
                      let name = original.filename else { return }
                byName[name] = (asset, original.dataSize)
            }
        }
        guard let (asset, size) = byName[item.name] else { return nil }
        if let size, size != item.size { return nil }
        return asset
    }

    // File name and length narrow the search, but only a verified content
    // match permits using a Photos thumbnail. Edits invalidate the proof.
    func thumbnail(_ item: MediaAsset, edge: Int) async -> NSImage? {
        guard let digest = item.receipt, !item.video,
              PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
              let asset = candidate(item), let date = asset.modificationDate else { return nil }
        let token = PreviewProofs.token(asset.localIdentifier, date, digest)
        let known = proofs.contains(token)
        let image = await Task.detached(priority: .userInitiated) {
            Self.read(asset, edge: edge, known: known, digest: digest)
        }.value
        if !known, image != nil { proofs.remember(token) }
        return image
    }

    static func verifiedThumbnail(_ bytes: Data, digest: String, edge: Int) -> NSImage? {
        guard PreviewProofs.matches(bytes, digest),
              let cg = try? DesktopModel.thumbnail(CGImageSourceCreateWithData(bytes as CFData, nil), edge: edge)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // Run synchronously on a worker, never on the main actor or index actor.
    // New imports already have proofs. Older imports need a one-time local
    // comparison before we can rely on PhotoKit's smaller rendition.
    private static func read(_ asset: PHAsset, edge: Int, known: Bool, digest: String) -> NSImage? {
        let options = PHImageRequestOptions()
        options.version = .original
        options.isNetworkAccessAllowed = false
        options.isSynchronous = true
        let manager = PHImageManager.default()
        var image: NSImage?
        if known {
            options.resizeMode = .fast
            let target = CGSize(width: edge, height: edge)
            manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { value, _ in
                image = value
            }
        } else {
            manager.requestImageDataAndOrientation(for: asset, options: options) { bytes, _, _, _ in
                if let bytes { image = verifiedThumbnail(bytes, digest: digest, edge: edge) }
            }
        }
        return image
    }
}
