import CoreFoundation
import Darwin
import Foundation

/// A bounded, newline-delimited JSON-RPC/MCP server. stdout contains protocol
/// replies only. Device, file and gallery work is confined to named tools.
final class BackendMCP {
    static let protocolVersion = "2025-06-18"
    static let maximumLine = 1_048_576
    static let exchangeFolder = "PuraLink"

    private struct Tool {
        let name: String
        let description: String
        let readOnly: Bool
        let properties: [String: Any]
        let required: [String]

        var schema: [String: Any] {
            ["type": "object", "properties": properties,
             "required": required, "additionalProperties": false]
        }
        var definition: [String: Any] {
            ["name": name, "description": description, "inputSchema": schema,
             "annotations": ["readOnlyHint": readOnly,
                             "destructiveHint": name == "pura_delete" || name == "pura_move",
                             "openWorldHint": false, "idempotentHint": readOnly]]
        }
    }

    private static func text(_ hint: String) -> [String: Any] {
        ["type": "string", "maxLength": 1024, "description": hint]
    }
    private static var folder: [String: Any] { text("手机公共目录下的相对路径。根目录传空字符串") }
    private static var fileName: [String: Any] { text("单个名称，不带目录") }
    private static var album: [String: Any] { text("完整相册名") }
    private static var page: [String: Any] {
        ["type": "integer", "minimum": 1, "maximum": 100000, "description": "从第 1 页起，每页最多 40 项"]
    }
    private static var tools: [Tool] { [
        Tool(name: "pura_status", description: "查询 USB、投屏和照片同步状态", readOnly: true,
             properties: [:], required: []),
        Tool(name: "pura_window", description: "按用户明确要求显示窗口、开始或停止投屏。画面只在 Mac 上显示", readOnly: false,
             properties: ["action": ["type": "string", "enum": ["show", "start", "stop"]]], required: ["action"]),
        Tool(name: "pura_files", description: "仅按用户要求列出指定公共文件夹的内容", readOnly: true,
             properties: ["folder": folder, "page": page], required: []),
        Tool(name: "pura_gallery", description: "仅按用户要求列出媒体元数据，不读取图片内容", readOnly: true,
             properties: ["album": album, "page": page], required: []),
        Tool(name: "pura_receive", description: "从手机公共文件夹下载单个文件到 ~/Downloads/PuraLink，拒绝覆盖", readOnly: false,
             properties: ["folder": folder, "name": fileName], required: ["folder", "name"]),
        Tool(name: "pura_send", description: "从 ~/Downloads/PuraLink 发送单个文件到手机，拒绝覆盖", readOnly: false,
             properties: ["folder": folder, "name": fileName], required: ["folder", "name"]),
        Tool(name: "pura_create_folder", description: "创建单个公共文件夹", readOnly: false,
             properties: ["folder": folder, "name": fileName], required: ["folder", "name"]),
        Tool(name: "pura_move", description: "在手机公共文件目录移动一项，不覆盖", readOnly: false,
             properties: ["sourceFolder": folder, "sourceName": fileName,
                          "destinationFolder": folder, "destinationName": fileName],
             required: ["sourceFolder", "sourceName", "destinationFolder", "destinationName"]),
        Tool(name: "pura_delete", description: "永久删除手机公共目录中的单个普通文件", readOnly: false,
             properties: ["folder": folder, "name": fileName], required: ["folder", "name"]),
        Tool(name: "pura_export", description: "将相册中的单个原件导出到 ~/Downloads/PuraLink，拒绝覆盖", readOnly: false,
             properties: ["album": album, "name": fileName], required: ["album", "name"])
    ] }

    private enum ToolFailure: Error {
        case message(String)
        var description: String {
            switch self { case .message(let text): text }
        }
    }

    private let version: String
    private let dispatchTool: (String, [String: Any]) throws -> Any
    private var initialized = false

    init(version: String, dispatch: @escaping (String, [String: Any]) throws -> Any) {
        self.version = version
        dispatchTool = dispatch
    }

    static func serve(hdc: URL, app: URL) {
        let version = (Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
        let exchange = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(exchangeFolder, isDirectory: true)
        let service = BackendMCP(version: version) { name, arguments in
            try execute(name, arguments: arguments, hdc: hdc, app: app, exchange: exchange)
        }
        defer { BackendMTP.shared.detach() }
        service.run()
    }

    func run(input: FileHandle = .standardInput, output: FileHandle = .standardOutput) {
        var line = Data()
        var oversized = false
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(input.fileDescriptor, bytes.baseAddress, bytes.count)
            }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            for byte in buffer[..<count] {
                if byte == 10 {
                    do {
                        try autoreleasepool {
                            if oversized {
                                try output.write(contentsOf: Self.reply(id: NSNull(), error: (-32700, "Parse error")))
                            } else if let response = process(line: line) {
                                try output.write(contentsOf: response)
                            }
                        }
                    } catch { return }
                    line.removeAll(keepingCapacity: line.count < 64 * 1024)
                    oversized = false
                } else if !oversized {
                    if line.count < Self.maximumLine { line.append(byte) }
                    else { line.removeAll(keepingCapacity: false); oversized = true }
                }
            }
        }
        // A partial final line is invalid. Do not echo it or wait after EOF.
    }

    func process(line: Data) -> Data? {
        guard line.count <= Self.maximumLine,
              let value = try? JSONSerialization.jsonObject(with: line),
              let packet = value as? [String: Any] else {
            return Self.reply(id: NSNull(), error: (-32700, "Parse error"))
        }
        let id = packet["id"]
        let responds = id != nil
        let safeID: Any = id.flatMap { Self.validID($0) ? $0 : nil } ?? NSNull()
        guard packet["jsonrpc"] as? String == "2.0", let method = packet["method"] as? String,
              id == nil || Self.validID(id) else {
            return Self.reply(id: safeID, error: (-32600, "Invalid Request"))
        }
        if method.hasPrefix("notifications/") {
            if method == "notifications/initialized" { initialized = true }
            return nil
        }
        guard responds else { return nil }
        let parameters = packet["params"] ?? [String: Any]()
        guard let params = parameters as? [String: Any] else {
            return Self.reply(id: safeID, error: (-32602, "Invalid params"))
        }
        if method == "initialize" {
            guard let version = params["protocolVersion"] as? String,
                  params["capabilities"] is [String: Any],
                  let client = params["clientInfo"] as? [String: Any],
                  client["name"] is String, client["version"] is String else {
                return Self.reply(id: safeID, error: (-32602, "Invalid params"))
            }
            initialized = true
            return Self.reply(id: safeID, result: [
                "protocolVersion": version == Self.protocolVersion ? version : Self.protocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "screenmoor", "version": self.version]
            ])
        }
        guard initialized else { return Self.reply(id: safeID, error: (-32000, "Not initialized")) }
        switch method {
        case "ping": return Self.reply(id: safeID, result: [:])
        case "tools/list":
            guard params.keys.allSatisfy({ $0 == "cursor" || $0 == "_meta" }),
                  params["_meta"] == nil || params["_meta"] is [String: Any] else {
                return Self.reply(id: safeID, error: (-32602, "Invalid params"))
            }
            return Self.reply(id: safeID, result: ["tools": Self.tools.map(\.definition)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Self.tools.first(where: { $0.name == name }),
                  params.keys.allSatisfy({ $0 == "name" || $0 == "arguments" || $0 == "_meta" }),
                  params["_meta"] == nil || params["_meta"] is [String: Any] else {
                return Self.reply(id: safeID, error: (-32602, "Invalid params"))
            }
            let arguments = params["arguments"] ?? [String: Any]()
            guard let args = arguments as? [String: Any] else {
                return Self.reply(id: safeID, error: (-32602, "Invalid params"))
            }
            do {
                try Self.validate(args, for: tool)
                let result = try dispatchTool(name, args)
                let bytes = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .sortedKeys])
                guard let json = String(data: bytes, encoding: .utf8) else { throw ToolFailure.message("操作未完成") }
                return Self.reply(id: safeID, result: ["content": [["type": "text", "text": json]], "isError": false])
            } catch let failure as ToolFailure {
                return Self.toolError(id: safeID, message: failure.description)
            } catch let failure as BackendError {
                return Self.toolError(id: safeID, message: failure.message)
            } catch {
                return Self.toolError(id: safeID, message: "操作失败，请检查设备、参数和文件权限")
            }
        default: return Self.reply(id: safeID, error: (-32601, "Method not found"))
        }
    }

    private static func validate(_ args: [String: Any], for tool: Tool) throws {
        guard Set(args.keys).isSubset(of: Set(tool.properties.keys)),
              Set(tool.required).isSubset(of: Set(args.keys)) else { throw ToolFailure.message("请核对参数") }
        for (key, value) in args {
            if key == "page" {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      CFNumberIsFloatType(number) == false,
                      (1...100000).contains(number.intValue) else { throw ToolFailure.message("页码无效") }
            } else {
                guard let text = value as? String, text.utf16.count <= 1024 else {
                    throw ToolFailure.message("请核对参数")
                }
                if key == "action" {
                    guard ["show", "start", "stop"].contains(text) else { throw ToolFailure.message("窗口操作无效") }
                } else if key.lowercased().contains("folder") {
                    _ = try BackendPath.folder(text)
                } else {
                    _ = try BackendPath.component(text)
                }
            }
        }
    }

    static func paginate<T>(_ items: [T], number: Any?) throws -> [String: Any] {
        let input = number ?? 1
        guard let value = input as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(value), (1...100000).contains(value.intValue) else {
            throw ToolFailure.message("页码无效")
        }
        let start = min(items.count, (value.intValue - 1) * 40)
        let end = min(items.count, start + 40)
        return ["page": value.intValue, "total": items.count, "hasMore": end < items.count,
                "items": Array(items[start..<end])]
    }

    private static func toolError(id: Any, message: String) -> Data {
        reply(id: id, result: ["content": [["type": "text", "text": message]], "isError": true])
    }

    private static func validID(_ value: Any?) -> Bool {
        guard let value else { return true }
        if value is NSNull { return true }
        if value is String { return true }
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }

    private static func reply(id: Any, result: Any? = nil, error: (Int, String)? = nil) -> Data {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let error { object["error"] = ["code": error.0, "message": error.1] }
        else { object["result"] = result ?? [:] }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return data + Data([10])
    }

    static func execute(_ name: String, arguments: [String: Any], hdc: URL, app: URL,
                                exchange: URL) throws -> Any {
        func field(_ key: String) -> String { arguments[key] as? String ?? "" }
        if name == "pura_window", field("action") != "start" {
            return try window(field("action"), app: app)
        }
        let device = BackendDevice(hdc: hdc)
        defer { device.cancel() }
        let targets = try device.usbTargets()
        if name == "pura_status" {
            let raw = try BackendSocket.request("activity")
            let activity = raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let model = targets.count == 1 ? try device.identity(serial: targets[0]).name : ""
            return ["activity": activity, "usbCount": targets.count, "model": model,
                    "usbLink": BackendUSB.linkStatus(authorized: targets.count),
                    "mirror": try BackendSocket.request("status"),
                    "photos": try BackendSocket.request("sync"), "exchange": exchange.path] as [String: Any]
        }
        guard targets.count == 1 else { throw ToolFailure.message("请只连接一台已授权 USB 调试的鸿蒙手机") }
        let serial = targets[0]
        if name == "pura_window" {
            switch try device.focus(serial: serial) {
            case .ready: return try window("start", app: app)
            case .locked: throw ToolFailure.message("请先解锁手机")
            case .protected: throw ToolFailure.message("当前页面受保护，请切换到其他页面后重试")
            case .unknown: throw ToolFailure.message("无法识别前台应用，请回到手机桌面后重试")
            }
        }
        let files = BackendFiles(device: device, serial: serial)
        let gallery = BackendGallery(device: device, serial: serial)
        let folder = try BackendPath.folder(field("folder"))
        if name == "pura_files" {
            let entries = try files.list(folder).sorted { $0.name < $1.name }
            var page = try paginate(entries, number: arguments["page"])
            page["items"] = try (page["items"] as! [BackendEntry]).map(Self.jsonObject)
            return page
        }
        if name == "pura_gallery" {
            let album = arguments["album"] as? String
            let entries = try gallery.list().filter { album == nil || album == $0.album }
            var page = try paginate(entries, number: arguments["page"])
            page["items"] = (page["items"] as! [BackendAsset]).map { item -> [String: Any] in
                var value: [String: Any] = ["album": item.album, "name": item.name,
                                            "size": item.size, "modified": item.modified]
                if let video = item.video { value["video"] = video }
                return value
            }
            return page
        }
        if name == "pura_move" {
            let source = try BackendPath.folder(field("sourceFolder")) + "/" + field("sourceName")
            let target = try BackendPath.folder(field("destinationFolder")) + "/" + field("destinationName")
            try files.move(source, to: target)
            return ["source": field("sourceName"), "destination": field("destinationName"), "result": "moved"]
        }
        let itemName = field("name")
        if name == "pura_create_folder" {
            try files.createDirectory(folder, name: itemName)
            return ["folder": folder + "/" + itemName, "result": "created"]
        }
        if name == "pura_delete" {
            try files.deleteFile(folder + "/" + itemName)
            return ["file": itemName, "result": "deleted"]
        }
        let path = try exchangePath(exchange, name: itemName)
        switch name {
        case "pura_send":
            var info = stat()
            guard Darwin.lstat(path.path, &info) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                throw ToolFailure.message("请在文件交换目录放入普通文件")
            }
            try files.upload(path, folder: folder)
        case "pura_receive":
            try assertAbsent(path)
            try files.download(folder + "/" + itemName, to: path)
        case "pura_export":
            try assertAbsent(path)
            let album = field("album")
            guard let item = try gallery.list().first(where: { $0.album == album && $0.name == itemName }) else {
                throw ToolFailure.message("找不到该媒体，请刷新相册")
            }
            try gallery.download(item, to: path)
        default: throw ToolFailure.message("未知操作")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.int64Value ?? 0
        return ["file": itemName, "bytes": size, "destination": name == "pura_send" ? "phone" : "Mac"] as [String: Any]
    }

    private static func jsonObject<T: Encodable>(_ value: T) throws -> Any {
        let data = try JSONEncoder().encode(value)
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func exchangePath(_ directory: URL, name: String) throws -> URL {
        let parent = directory.deletingLastPathComponent()
        var info = stat()
        guard Darwin.lstat(parent.path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid() else {
            throw ToolFailure.message("下载文件夹不可用")
        }
        if Darwin.lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw ToolFailure.message("文件交换目录不可用") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        guard Darwin.lstat(directory.path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == getuid() else {
            throw ToolFailure.message("文件交换目录不可用")
        }
        return directory.appendingPathComponent(try BackendPath.component(name), isDirectory: false)
    }

    private static func assertAbsent(_ path: URL) throws {
        var info = stat()
        if Darwin.lstat(path.path, &info) == 0 { throw ToolFailure.message("同名文件已存在") }
        guard errno == ENOENT else { throw ToolFailure.message("目标路径不可用") }
    }

    private static func window(_ action: String, app: URL) throws -> [String: String] {
        var state = try BackendSocket.request(action)
        if action != "stop" && state == "closed" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = [app.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ToolFailure.message("无法打开已安装的 ScreenMoor") }
        }
        if action != "stop" {
            for _ in 0..<30 where state == "no_device" || state == "closed" {
                Thread.sleep(forTimeInterval: 0.4)
                state = try BackendSocket.request(action)
            }
        }
        return ["mirror": state]
    }
}
