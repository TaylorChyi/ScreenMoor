import Darwin
import Foundation

#if !BACKEND_SUITE
@main
#endif
struct BackendMCPTest {
    static func main() throws {
        if CommandLine.arguments.contains("--stdio-probe") {
            BackendMCP(version: "2.0.0-test") { _, _ in [:] }.run()
            return
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm-mcp-\(getpid())-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try checkSocket(in: folder)
        try shutdownDuringResponse(in: folder)
        try checkProtocol(in: folder)
        try checkPersistentStdio()
        print("BackendMCPTest passed: socket and 10 isolated MCP tools")
    }

    private static func checkSocket(in folder: URL) throws {
        let socket = BackendSocket(directory: folder)
        try socket.start { "reply-" + $0 }
        for action in BackendSocket.actions {
            let response = try BackendSocket.request(action, directory: folder)
            precondition(response == "reply-" + action)
        }
        var info = stat()
        precondition(Darwin.lstat(folder.path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        precondition(Darwin.lstat(folder.appendingPathComponent("window.sock").path, &info) == 0 &&
                     info.st_mode & 0o777 == 0o600)
        precondition((try? BackendSocket.request("arbitrary", directory: folder)) == nil)
        socket.stop()
        let stopped = try BackendSocket.request("status", directory: folder)
        precondition(stopped == "closed")
    }

    private static func shutdownDuringResponse(in folder: URL) throws {
        // Stop and drop the last external reference while a handler is active.
        for _ in 0..<64 {
            let started = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            var server: BackendSocket? = BackendSocket(directory: folder)
            let released = { [weak server] in server == nil }
            try server!.start { action in
                started.signal()
                precondition(resume.wait(timeout: .now() + 5) == .success)
                return action
            }
            DispatchQueue.global().async {
                let reply = try? BackendSocket.request("status", directory: folder)
                precondition(reply == "status")
                done.signal()
            }
            precondition(started.wait(timeout: .now() + 5) == .success)
            server?.stop()
            server = nil
            resume.signal()
            precondition(done.wait(timeout: .now() + 5) == .success)
            let limit = DispatchTime.now() + 2
            while !released() && DispatchTime.now() < limit { usleep(1000) }
            precondition(released())
        }
    }

    private static func checkProtocol(in folder: URL) throws {
        var calls: [(String, [String: Any])] = []
        let service = BackendMCP(version: "2.0.0-test") { name, args in
            calls.append((name, args))
            return ["ok": true, "tool": name]
        }
        func packet(_ id: Any?, _ method: String, _ params: [String: Any] = [:]) -> Data {
            var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { body["id"] = id }
            return try! JSONSerialization.data(withJSONObject: body)
        }
        func reply(_ data: Data?) -> [String: Any] {
            guard let data, let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fatalError("JSON-RPC response")
            }
            return value
        }
        precondition((reply(service.process(line: packet(1, "tools/list")))["error"] as? [String: Any])?["code"] as? Int == -32000)
        precondition((reply(service.process(line: Data("{".utf8)))["error"] as? [String: Any])?["code"] as? Int == -32700)
        let hello = reply(service.process(line: packet(1, "initialize", [
            "protocolVersion": "2025-06-18", "capabilities": [:],
            "clientInfo": ["name": "synthetic", "version": "1"]
        ])))
        let result = hello["result"] as! [String: Any]
        precondition(result["protocolVersion"] as? String == "2025-06-18")
        precondition((result["serverInfo"] as? [String: Any])?["version"] as? String == "2.0.0-test")
        precondition(service.process(line: packet(nil, "notifications/initialized")) == nil)
        let listed = reply(service.process(line: packet(2, "tools/list")))
        let tools = (listed["result"] as! [String: Any])["tools"] as! [[String: Any]]
        let expected: Set<String> = ["pura_status", "pura_window", "pura_gallery", "pura_files", "pura_receive",
                                     "pura_send", "pura_create_folder", "pura_move", "pura_delete", "pura_export"]
        precondition(Set(tools.compactMap { $0["name"] as? String }) == expected)
        for item in tools {
            let schema = item["inputSchema"] as! [String: Any]
            precondition(schema["additionalProperties"] as? Bool == false)
            if ["pura_delete", "pura_move"].contains(item["name"] as? String ?? "") {
                let hints = item["annotations"] as! [String: Any]
                precondition(hints["destructiveHint"] as? Bool == true && hints["readOnlyHint"] as? Bool == false)
            }
        }
        let status = reply(service.process(line: packet(3, "tools/call", ["name": "pura_status", "arguments": [:]])))
        let call = status["result"] as! [String: Any]
        precondition(call["isError"] as? Bool == false && calls.count == 1)
        let content = call["content"] as! [[String: Any]]
        precondition((content.first?["text"] as? String)?.contains("pura_status") == true)

        let invalidCases: [[String: Any]] = [
            ["name": "pura_send", "arguments": ["folder": "Download", "name": "../private"]],
            ["name": "pura_receive", "arguments": ["folder": "Download", "name": "x", "extra": 1]],
            ["name": "pura_files", "arguments": ["folder": "../secret"]],
            ["name": "pura_files", "arguments": ["page": true]],
            ["name": "pura_files", "arguments": ["page": 1.5]],
            ["name": "pura_files", "arguments": ["page": 100001]],
            ["name": "pura_window", "arguments": ["action": "shell"]],
            ["name": "pura_delete", "arguments": ["folder": "", "name": "x", "recursive": true]]
        ]
        for (index, parameters) in invalidCases.enumerated() {
            let result = reply(service.process(line: packet(index + 10, "tools/call", parameters)))["result"] as! [String: Any]
            precondition(result["isError"] as? Bool == true)
        }
        precondition(calls.count == 1, "invalid calls must not reach the backend")
        let page = try BackendMCP.paginate(Array(0..<95), number: 3)
        precondition(page["page"] as? Int == 3 && (page["items"] as? [Int])?.count == 15 &&
                     page["hasMore"] as? Bool == false)
        precondition((try? BackendMCP.paginate([1, 2], number: true)) == nil)
        precondition((reply(service.process(line: packet("x", "not-a-method")))["error"] as? [String: Any])?["code"] as? Int == -32601)
        precondition(service.process(line: packet(nil, "ping")) == nil)

        let input = folder.appendingPathComponent("requests.txt")
        var request = packet(99, "ping")
        request.append(10)
        try request.write(to: input)
        let output = folder.appendingPathComponent("replies.txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let inputHandle = try FileHandle(forReadingFrom: input)
        let outputHandle = try FileHandle(forWritingTo: output)
        service.run(input: inputHandle, output: outputHandle)
        try inputHandle.close()
        try outputHandle.close()
        let outputData = try Data(contentsOf: output)
        precondition(String(data: outputData, encoding: .utf8)?.contains("\"id\":99") == true)
    }

    private static func checkPersistentStdio() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--stdio-probe"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        func send(_ id: Int) throws {
            let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id,
                                                                "method": "initialize",
                                                                "params": ["protocolVersion": "2025-06-18",
                                                                           "capabilities": [:],
                                                                           "clientInfo": ["name": "test", "version": "1"]]])
            input.fileHandleForWriting.write(data)
            input.fileHandleForWriting.write(Data([10]))
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            precondition(Darwin.poll(&descriptor, 1, 2000) == 1, "stdio response must arrive before input closes")
            let line = output.fileHandleForReading.availableData
            let result = try JSONSerialization.jsonObject(with: line) as! [String: Any]
            precondition(result["id"] as? Int == id)
        }
        try send(101)
        try send(102)
        try input.fileHandleForWriting.close()
    }
}
