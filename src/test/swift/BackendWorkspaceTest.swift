import Darwin
import Foundation

private final class Inbox: @unchecked Sendable {
    private var messages = [[String: Any]]()
    private let gate = NSCondition()
    private let owner = DispatchGroup()

    init(_ pipe: Pipe) {
        owner.enter()
        DispatchQueue.global().async { [self] in
            defer { owner.leave() }
            try! BackendChannel.lines(pipe.fileHandleForReading, limit: 512 * 1024) { line in
                precondition(line.starts(with: [83, 77, 32]))
                precondition(!String(decoding: line, as: UTF8.self).contains("FIXTURE123"))
                let event = try JSONSerialization.jsonObject(with: line.dropFirst(3)) as! [String: Any]
                gate.lock()
                messages.append(event)
                gate.signal()
                gate.unlock()
            }
        }
    }

    func next(_ label: String, _ predicate: ([String: Any]) -> Bool) -> [String: Any] {
        gate.lock()
        defer { gate.unlock() }
        let deadline = Date().addingTimeInterval(12)
        while true {
            if let index = messages.firstIndex(where: predicate) { return messages.remove(at: index) }
            guard gate.wait(until: deadline) else { fatalError("No response for " + label) }
        }
    }

    func reply(_ id: Int) -> [String: Any] { next("request \(id)") { $0["id"] as? Int == id } }

    func discardStates() {
        gate.lock()
        messages.removeAll { $0["mirror"] != nil }
        gate.unlock()
    }

    func join() { precondition(owner.wait(timeout: .now() + 3) == .success) }
}

@main
struct BackendWorkspaceTest {
    static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        #if BACKEND_SUITE
        if CommandLine.arguments.contains("--stdio-probe") {
            try BackendMCPTest.main()
            return
        }
        try BackendDeviceTest.main()
        try BackendMetricsTest.main()
        try BackendMTPTest.main()
        try BackendFilesTest.main()
        try BackendPhotosTest.main()
        try BackendMCPTest.main()
        #endif
        try protocolChecks()
        try integration()
        print("Swift workspace integration passed (synthetic HDC, photos, mirror, socket and stdio)")
    }

    static func protocolChecks() throws {
        var link = BackendWorkspace.Attachment()
        for _ in 0..<10000 {
            precondition(link.update(["same"], sessions: [17]))
            precondition(!link.update([], sessions: [17]))
            precondition(!link.update(["same"], sessions: [17]))
            precondition(link.update(["same"], sessions: [19]))
            precondition(link.update([], sessions: []))
        }
        let theme = try JSONDecoder().decode(BackendRequest.self, from: Data(#"{"op":"theme-dark"}"#.utf8))
        precondition(theme.id == 0 && theme.session == 0)
        let bad = [#"{"event":"drop","paths":["file"],"gallery":false}"#,
                   #"{"event":"stats","backend":"foo","decoded":-1,"dropped":0}"#,
                   #"{"event":"choice","token":1,"choice":"overwrite","all":true}"#,
                   #"{"event":"state","state":"unlock"}"#]
        for line in bad { precondition((try? BackendMirror.Event.parse(Data(line.utf8))) == nil) }
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("123456\n".utf8))
        try pipe.fileHandleForWriting.close()
        do {
            try BackendChannel.lines(pipe.fileHandleForReading, limit: 5) { _ in fatalError("Oversized frame") }
            fatalError("Unbounded frame")
        } catch is BackendError {}
    }

    static func integration() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("sm-test-\(getpid())-\(UUID().uuidString.prefix(5))")
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        let paths = BackendWorkspace.Paths(app: root.appendingPathComponent("Test.app"),
                                            ipc: root.appendingPathComponent("ipc"))
        func script(_ file: URL, _ source: String) throws {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(("#!/bin/sh\n" + source + "\n").utf8).write(to: file)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        try script(paths.hdc, #"""
        if [ "$1" = list ]; then printf 'FIXTURE123 USB Connected device\n'; exit 0; fi
        case "$4" in
          *product.brand*) printf 'SM1\nHUAWEI\nphone\nExample\nX\n7\nSM2\n' ;;
          *PURA_INDEX_DONE*) printf '4 150 ./abc/second.jpg\nPURA_INDEX_DONE\n' ;;
          *SM_LIST_DONE*) printf 'Readme|-rw-r--r--|7\nSM_LIST_DONE' ;;
          *'printf D'*) printf D ;;
          *) exit 1 ;;
        esac
        """#)
        try script(paths.mirror, #"""
        [ "$1" = --session ] || exit 1
        IFS= read -r config || exit 1
        printf '%s\n' '{"event":"state","state":"protected"}' '{"event":"stats","decoded":3,"dropped":1,"backend":"mock"}' '{"event":"state","state":"streaming"}'
        while IFS= read -r cmd; do
          case "$cmd" in
            *close*) exit 0 ;;
            *conflict*) echo '{"event":"choice","token":42,"choice":"skip","all":false}' ;;
            *feedback*) echo '{"event":"drop","paths":["/sample.txt"],"gallery":false}' ;;
          esac
        done
        """#)
        let input = Pipe()
        let output = Pipe()
        let inbox = Inbox(output)
        let workspace = BackendWorkspace(paths: paths, nativeUSB: true, output: output.fileHandleForWriting) {
            device, _, _, manual, progress, indexed in
            if manual {
                progress("manual")
                while !device.cancelled { usleep(20_000) }
                return "stale"
            }
            indexed([BackendAsset(album: "abc", name: "first.png", size: 3, modified: 3, video: false)])
            return "无新增"
        }
        let running = DispatchGroup()
        running.enter()
        DispatchQueue.global().async {
            workspace.run(input: input.fileHandleForReading)
            running.leave()
        }
        let initial = inbox.next("attachment") { $0["online"] as? Bool == true }
        let session = initial["session"] as! Int
        precondition((initial["deviceKey"] as? String)?.count == 64)
        precondition(initial["supported"] as? Bool == true)
        func send(_ op: String, id: Int = 0, options: [String: Any] = [:]) throws {
            let args = options.merging(["op": op, "session": session, "id": id]) { a, _ in a }
            try input.fileHandleForWriting.write(contentsOf: BackendChannel.packet(args))
        }
        func request(_ action: String) throws -> String {
            try BackendSocket.request(action, directory: paths.ipc)
        }
        _ = inbox.next("automatic scan") { $0["photos"] as? String == "无新增" }
        _ = inbox.next("privacy") { $0["mirrorBlock"] as? String == "PROTECTED" }
        _ = inbox.next("stream") { $0["mirror"] as? String == "streaming" }
        let activity = try JSONSerialization.jsonObject(with: Data(request("activity").utf8)) as! [String: Any]
        precondition(activity["decodedFrames"] as? Int == 3 && activity["droppedFrames"] as? Int == 1)
        precondition(activity["mirrorTrigger"] as? String == "connection")
        precondition(activity["firstFrameAt"] != nil && activity["connectionScanFinishedAt"] != nil)
        for id in 1...2 {
            try send("gallery", id: id)
            let result = inbox.reply(id)["value"] as! [String: Any]
            let items = result["items"] as! [[String: Any]]
            precondition(items.first?["name"] as? String == (id == 1 ? "first.png" : "second.jpg"))
        }
        try send("files", id: 3)
        precondition((inbox.reply(3)["value"] as? [[String: Any]])?.first?["size"] as? Int == 7)
        try send("files", id: 4, options: ["session": session + 1])
        precondition(inbox.reply(4)["error"] != nil)
        try send("resolve-conflict", id: 42, options: ["targetName": "sample.txt"])
        _ = inbox.next("choice") { $0["choice"] as? String == "skip" }
        try send("mirror-feedback", options: ["destination": "ok"])
        _ = inbox.next("drop") { $0["dropSession"] as? Int == session }
        try send("sync-if-idle")
        _ = inbox.next("manual scan") { $0["photos"] as? String == "manual" }
        try send("pause-sync")
        _ = inbox.next("paused") { ($0["photos"] as? String)?.contains("已暂停") == true }
        for _ in 0..<10 {
            inbox.discardStates()
            let stopping = try request("stop")
            precondition(stopping == "stopping")
            _ = inbox.next("stopped") { $0["mirror"] as? String == "idle" }
            _ = try request("start")
            _ = inbox.next("resumed") { $0["mirror"] as? String == "streaming" }
        }
        try input.fileHandleForWriting.close()
        precondition(running.wait(timeout: .now() + 8) == .success)
        try output.fileHandleForWriting.close()
        inbox.join()
        let final = try request("status")
        precondition(final == "closed")
    }
}
