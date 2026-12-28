import Foundation
import Darwin

#if !BACKEND_SUITE
@main
#endif
struct BackendFilesTest {
    static func main() throws {
        let work = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("target/backend-files-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let docs = work.appendingPathComponent("Docs/Download")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let sample = docs.appendingPathComponent("note.txt")
        try Data("sample".utf8).write(to: sample)
        try FileManager.default.createSymbolicLink(at: docs.appendingPathComponent("linked"), withDestinationURL: work)
        let tool = work.appendingPathComponent("fake-hdc")
        let fake = #"""
        #!/bin/bash
        set -e
        cd "$(dirname "$0")"
        find() {
          if [[ " $* " == *" -printf "* ]]; then
            test "${SM_FAIL_LIST:-0}" != 1 || return 17
            if [[ "$*" == *"-printf 1"* ]]; then
              python3 -c 'import os,sys; sys.stdout.write("1"*sum(1 for e in os.scandir(".") if not e.name.startswith(".") and not e.is_symlink() and (e.is_file() or e.is_dir())))'
            else
              python3 -c 'import os,stat; [(print(e.name+"|"+("d" if e.is_dir(follow_symlinks=False) else "-")+"---------|"+str(e.stat(follow_symlinks=False).st_size))) for e in os.scandir(".") if not e.is_symlink()]'
            fi
          else /usr/bin/find "$@"; fi
        }
        export -f find
        if [[ "$1" == list ]]; then printf 'SYNTHETIC001 USB Connected device\n'; exit 0; fi
        case "$3" in
          shell)
            if [[ "$4" == *PURA_INDEX_DONE* ]]; then printf '6 42 ./album/test.jpg\nPURA_INDEX_DONE\n'; exit 0; fi
            translated=$(python3 -c 'import sys; s=sys.argv[1].replace("/storage/media/100/local/files/Docs", sys.argv[2]+"/Docs"); s=s.replace("stat -c '\''%s|%i|%y|%z'\''", "stat -f '\''%z|%i|%Sm|%Sc'\''").replace("stat -c %s", "stat -f %z"); print(s)' "$4" "$(pwd)")
            /bin/bash -c "$translated" ;;
          file)
            case "$4" in
              recv) if [[ "$5" == "/mnt/data/100/media_fuse/Photo/album/test.jpg" ]]; then printf sample > "$6"; exit 0; fi
                from="$(pwd)/Docs${5#/storage/media/100/local/files/Docs}"; if [[ "${SM_RECV_LINK:-0}" == 1 ]]; then rm -f "$6"; ln -s "$from" "$6"; else cp "$from" "$6"; fi ;;
              send) to="$(pwd)/Docs${6#/storage/media/100/local/files/Docs}"; test ! -e "$to"; cp "$5" "$to" ;;
              *) exit 1 ;;
            esac ;;
          *) exit 1 ;;
        esac
        """#
        try Data(fake.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let device = BackendDevice(hdc: tool)
        let files = BackendFiles(device: device, serial: "SYNTHETIC001", useMTP: false)
        let gallery = BackendGallery(device: device, serial: "SYNTHETIC001")
        let root = BackendPath.root + "/Download"

        func fails(_ operation: () throws -> Void) {
            do { try operation(); preconditionFailure("Expected a rejected operation") }
            catch is BackendError { }
            catch { preconditionFailure("Unexpected error \(error)") }
        }
        func verify(_ file: URL, equals expected: String) throws {
            let data = try Data(contentsOf: file)
            precondition(data == Data(expected.utf8))
        }
        fails { try files.createDirectory(root + "/../Escape", name: "x") }
        fails { try files.createDirectory(root + "/linked", name: "x") }
        fails { try files.download(root + "/linked", to: work.appendingPathComponent("bad")) }
        fails { try files.readRange(root + "/note.txt", version: "bad", offset: 0, count: 1,
                                    to: work.appendingPathComponent("bad")) }
        fails { try files.readRange(root + "/note.txt", version: "6|1|x|y", offset: 5, count: 2,
                                    to: work.appendingPathComponent("bad")) }
        let escape = work.appendingPathComponent("link-target")
        try FileManager.default.createDirectory(at: escape, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("link-parent"), withDestinationURL: escape)
        fails { try files.download(root + "/note.txt", to: work.appendingPathComponent("link-parent/no.txt")) }

        let version = try files.fileVersion(root + "/note.txt")
        precondition(version.hasPrefix("6|"))
        let listed = try files.list(root)
        precondition(listed.contains { $0.name == "note.txt" && !$0.directory })
        let directCount = try files.directCount(root)
        precondition(directCount == 1)
        setenv("SM_FAIL_LIST", "1", 1)
        fails { _ = try files.list(root) }
        fails { _ = try files.directCount(root) }
        unsetenv("SM_FAIL_LIST")
        let exact = work.appendingPathComponent("downloaded.txt")
        try files.download(root + "/note.txt", to: exact)
        try verify(exact, equals: "sample")
        setenv("SM_RECV_LINK", "1", 1)
        let rejected = work.appendingPathComponent("rejected.txt")
        fails { try files.download(root + "/note.txt", to: rejected) }
        precondition(!FileManager.default.fileExists(atPath: rejected.path))
        unsetenv("SM_RECV_LINK")
        let alias = FileManager.default.temporaryDirectory.appendingPathComponent("screenmoor-alias-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: alias) }
        try files.download(root + "/note.txt", to: alias)
        try verify(alias, equals: "sample")
        let tmpAlias = URL(fileURLWithPath: "/tmp/screenmoor-alias-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tmpAlias) }
        try files.download(root + "/note.txt", to: tmpAlias)
        try verify(tmpAlias, equals: "sample")
        fails { try files.download(root + "/note.txt", to: exact) }
        try verify(exact, equals: "sample")

        try files.createDirectory(root, name: "New")
        precondition(FileManager.default.fileExists(atPath: docs.appendingPathComponent("New").path))
        let existingDirectory = work.appendingPathComponent("existing-directory")
        try FileManager.default.createDirectory(at: existingDirectory, withIntermediateDirectories: false)
        fails { try files.downloadTree(root + "/New", to: existingDirectory) }
        try files.move(root + "/note.txt", to: root + "/renamed.txt")
        let moved = root + "/renamed.txt"
        guard let undo = files.undoVersion(moved) else { preconditionFailure("Missing undo receipt") }
        try files.undoMove(moved, to: root + "/note.txt", version: undo)
        precondition(FileManager.default.fileExists(atPath: sample.path))
        fails { try files.undoMove(moved, to: root + "/note.txt", version: undo) }
        try files.copy(root + "/note.txt", to: root + "/copy.txt")
        try verify(docs.appendingPathComponent("copy.txt"), equals: "sample")
        try files.deleteFile(root + "/copy.txt")
        fails { try files.deleteFile(root + "/New") }

        let upload = work.appendingPathComponent("upload.txt")
        try Data("upload".utf8).write(to: upload)
        try files.upload(upload, folder: root)
        try verify(docs.appendingPathComponent("upload.txt"), equals: "upload")
        fails { try files.upload(upload, folder: root) }
        let blockedUpload = work.appendingPathComponent("linked-upload.txt")
        try FileManager.default.createSymbolicLink(at: blockedUpload, withDestinationURL: upload)
        fails { try files.upload(blockedUpload, folder: root) }

        let request = BackendRequest(id: 1, op: "file-rename", session: 1, folder: "Download",
                                     paths: ["note.txt"], items: nil, destination: "through.txt",
                                     range: nil, targetName: nil)
        guard let receipt = try BackendTransfers.perform(request, files: files, gallery: gallery) as? BackendEditReceipt else {
            preconditionFailure("Expected edit receipt")
        }
        precondition(receipt.done && receipt.undo.count == 1)
        #if BACKEND_SUITE
        // Route MCP requests all the way through the file operations, using only the temporary fixture.
        let exchange = work.appendingPathComponent("PuraLink")
        func call(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
            try BackendMCP.execute(name, arguments: args, hdc: tool, app: work, exchange: exchange) as! [String: Any]
        }
        let page = try call("pura_files", ["folder": "Download"])
        precondition(page["total"] as? Int == 3)
        let media = try call("pura_gallery", ["album": "album"])
        precondition(media["total"] as? Int == 1)
        _ = try call("pura_export", ["album": "album", "name": "test.jpg"])
        try verify(exchange.appendingPathComponent("test.jpg"), equals: "sample")
        _ = try call("pura_receive", ["folder": "Download", "name": "through.txt"])
        try verify(exchange.appendingPathComponent("through.txt"), equals: "sample")
        let duplicate = try? call("pura_receive", ["folder": "Download", "name": "through.txt"])
        precondition(duplicate == nil)
        _ = try call("pura_create_folder", ["folder": "Download", "name": "fromMac"])
        let args = ["folder": "Download/fromMac", "name": "through.txt"]
        _ = try call("pura_send", args)
        try verify(docs.appendingPathComponent("fromMac/through.txt"), equals: "sample")
        _ = try call("pura_move", ["sourceFolder": args["folder"]!, "sourceName": "through.txt",
                                   "destinationFolder": "Download", "destinationName": "returned.txt"])
        _ = try call("pura_delete", ["folder": "Download", "name": "returned.txt"])
        precondition(!FileManager.default.fileExists(atPath: docs.appendingPathComponent("returned.txt").path))
        try verify(docs.appendingPathComponent("through.txt"), equals: "sample")
        #endif
        let cancelled = BackendDevice(hdc: tool)
        cancelled.cancel()
        let result = BackendTransfers.each([1, 2], device: cancelled) { _ in preconditionFailure("Cancelled batch must not run") }
        precondition(result.cancelled && result.succeeded == 0 && result.total == 2)
        print("Backend files path, transfer, conflict, undo and cancellation checks passed")
    }
}
