import Foundation
import CryptoKit

private final class PhotoTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    var active: Bool { lock.lock(); defer { lock.unlock() }; return !stopped }
}

#if !BACKEND_SUITE
@main
#endif
struct BackendPhotosTest {
    static func main() throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory
        let safeTemporary = temporary.path.hasPrefix("/var/")
            ? URL(fileURLWithPath: "/private" + temporary.path, isDirectory: true) : temporary
        let base = safeTemporary
            .appendingPathComponent("ScreenMoor-BackendPhotos-Test-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let library = base.appendingPathComponent("Test.photoslibrary")
        try fm.createDirectory(at: library, withIntermediateDirectories: false)
        let config = base.appendingPathComponent("photos-library.path")
        try Data((library.path + "\n").utf8).write(to: config)
        precondition(BackendPhotos.configuredLibrary(config)?.path == library.path)
        try Data((library.path + "\n" + library.path + "\n").utf8).write(to: config)
        precondition(BackendPhotos.configuredLibrary(config) == nil)
        try Data((library.path + "\n").utf8).write(to: config)

        let listing = "3 123 ./旅行/海边.jpg\n7 124.5 ./旅行/holiday.MOV\n0 124 ./旅行/empty.jpg\n4 200 ./旅行/.hidden.jpg\n5 201 ./nested/deep/too.jpg\nPURA_INDEX_DONE\n"
        let parsed = try BackendGallery.parse(listing)
        precondition(parsed.count == 2 && parsed[0].video == true && parsed[1].name == "海边.jpg")
        let windowsListing = "3 123 ./旅行/海边.jpg\r\n3 .5 ./旅行/bad.jpg\r\nPURA_INDEX_DONE\r\n"
        let windowsParsed = try BackendGallery.parse(windowsListing)
        precondition(windowsParsed.count == 1)
        do { _ = try BackendGallery.parse("3 123 ./旅行/海边.jpg\n") ; preconditionFailure("missing terminator") }
        catch { }
        let asset = BackendAsset(album: "旅行", name: "海边.jpg", size: 3, modified: 123, video: false)
        let key = BackendPhotos.key("phone-one", asset)
        let expected = ["phone-one", "旅行", "海边.jpg", "3", "123"].joined(separator: "\0")
        let reference = SHA256.hash(data: Data(expected.utf8)).map { String(format: "%02x", $0) }.joined()
        precondition(key == reference)

        let fixture = base.appendingPathComponent("source.jpg")
        try Data("abc".utf8).write(to: fixture)
        let receipt = base.appendingPathComponent("photos/imported.sha256")
        let hash = try BackendGallery.digest(fixture)
        let other = BackendAsset(album: "旅行", name: "海边.jpg", size: 3, modified: 124, video: false)
        try fm.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("bad line\n" + key + " " + hash + "\n").utf8).write(to: receipt)
        precondition(BackendPhotos.media([asset], serial: "phone-one", receipts: receipt)[0].receipt == hash)
        precondition(BackendPhotos.media([asset], serial: "phone-two", receipts: receipt)[0].receipt == nil)
        precondition(BackendPhotos.media([other], serial: "phone-one", receipts: receipt)[0].receipt == nil)

        // All process and PhotoKit interactions below use isolated executables and fixtures.
        try fm.removeItem(at: receipt)
        let hdc = base.appendingPathComponent("fake-hdc")
        let helper = base.appendingPathComponent("fake-photos")
        let hdcScript = """
        #!/bin/sh
        shift 2
        if [ "$1" = shell ]; then
          case "$2" in
            *find*) printf '3 123 ./旅行/海边.jpg\\nPURA_INDEX_DONE\\n' ;;
            *) printf X ;;
          esac
        elif [ "$1" = file ] && [ "$2" = recv ]; then
          /bin/cp '\(fixture.path)' "$4"
        fi
        """
        let helperScript = """
        #!/bin/sh
        chunks=0
        while IFS= read -r manifest; do
          case "$manifest" in
            *'"manifest":"chunk"'*) chunks=$((chunks+1)) ;;
            *'"manifest":"end"'*) break ;;
          esac
        done
        printf 'determined\\n'
        if [ "$chunks" -eq 0 ]; then printf 'album 1 0\\n'; exit 0; fi
        printf 'indexing\\nready\\n'
        while IFS= read -r item; do
          case "$item" in
            *'"path":""'*) printf 'album 1 0\\n'; exit 0 ;;
            *) printf 'added\\n' ;;
          esac
        done
        """
        try Data(hdcScript.utf8).write(to: hdc)
        try Data(helperScript.utf8).write(to: helper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let device = BackendDevice(hdc: hdc)
        let gallery = BackendGallery(device: device, serial: "ABCDEF1234")
        let download = base.appendingPathComponent("download.jpg")
        try gallery.download(asset, to: download)
        let downloadedHash = try BackendGallery.digest(download)
        precondition(downloadedHash == hash)
        precondition(fm.fileExists(atPath: download.path))
        var rejectedOverwrite = false
        do { try gallery.download(asset, to: download) }
        catch let error as BackendError { rejectedOverwrite = error.conflict }
        precondition(rejectedOverwrite, "overwrite")
        if base.path.hasPrefix("/private/var/") {
            let alias = URL(fileURLWithPath: String(base.path.dropFirst("/private".count)))
            try gallery.download(asset, to: alias.appendingPathComponent("system-alias.jpg"))
            precondition(fm.fileExists(atPath: base.appendingPathComponent("system-alias.jpg").path))
        }
        let link = base.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: receipt.deletingLastPathComponent())
        do { try gallery.download(asset, to: link.appendingPathComponent("bad.jpg")); preconditionFailure("linked parent") }
        catch { }

        let sync = BackendPhotos(gallery: gallery, serial: "ABCDEF1234", helper: helper,
                                 root: receipt.deletingLastPathComponent(), config: config)
        let result = try sync.sync(manual: true, active: { true }, progress: { _ in }, indexed: { _ in })
        precondition(result.hasPrefix("新增 1 项 · 已有 0 项"), result)
        precondition(BackendPhotos.media([asset], serial: "ABCDEF1234", receipts: receipt)[0].receipt == hash)
        let second = try sync.sync(manual: false, active: { true }, progress: { _ in }, indexed: { _ in })
        precondition(second.hasPrefix("无新增"), second)
        let undecidedHelper = base.appendingPathComponent("fake-photos-undetermined")
        let undecidedScript = """
        #!/bin/sh
        while IFS= read -r manifest; do
          case "$manifest" in *'"manifest":"end"'*) break ;; esac
        done
        printf 'undetermined\\n'
        IFS= read -r granted || exit 2
        [ "$granted" = true ] || exit 3
        printf 'indexing\\nready\\n'
        while IFS= read -r item; do
          case "$item" in
            *'"path":""'*) printf 'album 1 0\\n'; exit 0 ;;
            *) printf 'added\\n' ;;
          esac
        done
        """
        try Data(undecidedScript.utf8).write(to: undecidedHelper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: undecidedHelper.path)
        let anotherGallery = BackendGallery(device: device, serial: "ABCDEF1235")
        let another = BackendPhotos(gallery: anotherGallery, serial: "ABCDEF1235", helper: undecidedHelper,
                                    root: receipt.deletingLastPathComponent(), config: config)
        let authorised = try another.sync(manual: true, active: { true }, progress: { _ in }, indexed: { _ in })
        precondition(authorised.hasPrefix("新增 0 项 · 已有 1 项"), authorised)
        precondition(BackendPhotos.media([asset], serial: "ABCDEF1235", receipts: receipt)[0].receipt == hash)
        let contents = try fm.contentsOfDirectory(atPath: receipt.deletingLastPathComponent().path)
        precondition(!contents.contains { $0.hasPrefix("stage-v1-") })

        // More than one manifest chunk must use one helper and one indexing pass.
        let manyHDC = base.appendingPathComponent("fake-hdc-many")
        let manyScript = """
        #!/bin/sh
        shift 2
        if [ "$1" = shell ]; then
          i=0
          while [ "$i" -lt 4097 ]; do
            printf '3 123 ./旅行/item-%04d.jpg\\n' "$i"
            i=$((i+1))
          done
          printf 'PURA_INDEX_DONE\\n'
        fi
        """
        try Data(manyScript.utf8).write(to: manyHDC)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: manyHDC.path)
        let launches = base.appendingPathComponent("launches")
        let chunkLog = base.appendingPathComponent("chunks")
        let streamed = base.appendingPathComponent("fake-photos-streamed")
        let streamedScript = """
        #!/bin/sh
        printf 1 >> '\(launches.path)'
        while IFS= read -r message; do
          case "$message" in
            *'"manifest":"chunk"'*) printf C >> '\(chunkLog.path)' ;;
            *'"manifest":"end"'*) break ;;
          esac
        done
        printf 'determined\\nindexing\\nready\\n'
        while IFS= read -r item; do printf 'exists\\n'; done
        """
        try Data(streamedScript.utf8).write(to: streamed)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: streamed.path)
        let manyGallery = BackendGallery(device: BackendDevice(hdc: manyHDC), serial: "ABCDEF9999")
        let flag = PhotoTestFlag()
        let manySync = BackendPhotos(gallery: manyGallery, serial: "ABCDEF9999", helper: streamed,
                                     root: receipt.deletingLastPathComponent(), config: config)
        let paused = try manySync.sync(manual: false, active: { flag.active },
                                       progress: { text in if text.contains("核对 Apple 照片中的原件") { flag.stop() } },
                                       indexed: { _ in })
        precondition(paused == "同步已暂停")
        let launchCount = try String(contentsOf: launches, encoding: .utf8)
        let chunksSent = try String(contentsOf: chunkLog, encoding: .utf8)
        precondition(launchCount == "1")
        precondition(chunksSent == "CC")

        // A helper that never reads cannot hold the import worker or process indefinitely.
        let stalled = base.appendingPathComponent("fake-photos-stalled")
        try Data("#!/bin/sh\nexec /bin/sleep 10\n".utf8).write(to: stalled)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stalled.path)
        let stalledSync = BackendPhotos(gallery: manyGallery, serial: "ABCDEF9999", helper: stalled,
                                        root: receipt.deletingLastPathComponent(), config: config,
                                        writeTimeout: 0.4)
        let started = Date()
        do { _ = try stalledSync.sync(manual: false, active: { true }, progress: { _ in }, indexed: { _ in }) ;
             preconditionFailure("stalled writer") }
        catch let error as BackendError { precondition(error.message.contains("写入超时")) }
        precondition(Date().timeIntervalSince(started) < 5)

        let cancelMarker = base.appendingPathComponent("stalled-started")
        let cancellableHelper = base.appendingPathComponent("fake-photos-cancellable")
        try Data("#!/bin/sh\nprintf 1 > '\(cancelMarker.path)'\nexec /bin/sleep 10\n".utf8)
            .write(to: cancellableHelper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cancellableHelper.path)
        let cancellation = PhotoTestFlag()
        DispatchQueue.global(qos: .utility).async {
            let deadline = Date().addingTimeInterval(3)
            while !FileManager.default.fileExists(atPath: cancelMarker.path) && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            Thread.sleep(forTimeInterval: 0.1)
            cancellation.stop()
        }
        let cancellable = BackendPhotos(gallery: manyGallery, serial: "ABCDEF9999", helper: cancellableHelper,
                                        root: receipt.deletingLastPathComponent(), config: config,
                                        writeTimeout: 3)
        let cancelled = try cancellable.sync(manual: false, active: { cancellation.active },
                                              progress: { _ in }, indexed: { _ in })
        precondition(cancelled == "同步已暂停")

        // Broken pipes must return an error without terminating the host with SIGPIPE.
        let closed = base.appendingPathComponent("fake-photos-closed")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: closed)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path)
        let closedSync = BackendPhotos(gallery: manyGallery, serial: "ABCDEF9999", helper: closed,
                                       root: receipt.deletingLastPathComponent(), config: config,
                                       writeTimeout: 0.4)
        do { _ = try closedSync.sync(manual: false, active: { true }, progress: { _ in }, indexed: { _ in }) ;
             preconditionFailure("closed writer") }
        catch is BackendError { }
        print("BackendPhotosTest passed")
    }
}
