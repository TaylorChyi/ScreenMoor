import Foundation
import Darwin

/// One cancellable HDC request. Call blocking methods on a worker, never the main actor.
final class BackendDevice: @unchecked Sendable {
    struct Identity: Sendable {
        let brand: String
        let type: String
        let name: String
        let model: String
        let version: String
        let supported: Bool
    }
    enum Focus: String, Sendable { case ready = "READY", locked = "LOCKED", protected = "PROTECTED", unknown = "UNKNOWN" }

    let hdc: URL
    private let progress: (@Sendable (Int64) -> Void)?
    private let lock = NSLock()
    private var isCancelled = false
    private var processes: [ObjectIdentifier: Process] = [:]
    private var finishedBytes: Int64 = 0
    private var lastProgress = Date.distantPast

    init(hdc: URL, progress: (@Sendable (Int64) -> Void)? = nil) {
        self.hdc = hdc
        self.progress = progress
    }

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return isCancelled }

    func cancel() {
        lock.lock()
        isCancelled = true
        let active = Array(processes.values)
        lock.unlock()
        for process in active where process.isRunning { process.terminate() }
    }

    func check() throws {
        if cancelled { throw BackendError("操作已取消") }
    }

    func report(_ bytes: Int64) {
        guard bytes >= 0 else { return }
        lock.lock()
        let now = Date()
        let shouldSend = now.timeIntervalSince(lastProgress) >= 0.35 && !isCancelled
        let value = finishedBytes.addingReportingOverflow(bytes)
        if shouldSend { lastProgress = now }
        lock.unlock()
        if shouldSend && !value.overflow { progress?(value.partialValue) }
    }

    func completed(_ bytes: Int64) {
        guard bytes >= 0 else { return }
        lock.lock()
        let total = finishedBytes.addingReportingOverflow(bytes)
        if !total.overflow { finishedBytes = total.partialValue }
        let value = finishedBytes
        lastProgress = Date()
        let active = !isCancelled
        lock.unlock()
        if active { progress?(value) }
    }

    private static func serialIsSafe(_ serial: String) -> Bool {
        serial.range(of: "^[A-Za-z0-9_-]{8,}$", options: .regularExpression) != nil
    }

    private func command(_ serial: String, _ arguments: [String]) throws -> [String] {
        guard Self.serialIsSafe(serial) else { throw BackendError("设备标识无效") }
        return ["-t", serial] + arguments
    }

    private func start(_ arguments: [String]) throws -> (Process, Pipe) {
        try check()
        guard hdc.isFileURL, hdc.path.hasPrefix("/") else { throw BackendError("设备工具不可用") }
        let process = Process()
        process.executableURL = hdc
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw BackendError("设备工具无法启动") }
        lock.lock()
        processes[ObjectIdentifier(process)] = process
        let shouldStop = isCancelled
        lock.unlock()
        if shouldStop, process.isRunning { process.terminate() }
        return (process, pipe)
    }

    private func reap(_ process: Process) {
        if process.isRunning { process.terminate() }
        let deadline = Date().addingTimeInterval(0.5)
        while process.isRunning && Date() < deadline { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        lock.lock()
        processes.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    private func run(_ arguments: [String], timeout: TimeInterval, limit: Int,
                     sample: (() -> Void)? = nil) throws -> Data {
        guard timeout > 0, timeout <= 3600, limit > 0, limit <= 64 * 1024 * 1024 else { throw BackendError("设备请求参数无效") }
        let (process, pipe) = try start(arguments)
        defer { reap(process) }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, flags) }
        let deadline = Date().addingTimeInterval(timeout)
        var result = Data()
        var eof = false
        while !eof || process.isRunning {
            try check()
            if Date() >= deadline { throw BackendError("连接超时，请检查 USB") }
            sample?()
            if eof { usleep(20_000); continue }
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard result.count <= limit - count else { throw BackendError("设备响应过大") }
                result.append(contentsOf: buffer.prefix(count))
            } else if count == 0 { eof = true }
            else if errno == EAGAIN || errno == EINTR {
                var pollItem = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&pollItem, 1, 50)
            } else { throw BackendError("设备连接已断开") }
        }
        process.waitUntilExit()
        try check()
        guard process.terminationStatus == 0 else { throw BackendError("手机拒绝访问或连接已断开") }
        guard let output = String(data: result, encoding: .utf8) else { throw BackendError("设备响应格式无效") }
        if output.range(of: "(?im)^\\h*\\[(?:fail|error)\\]", options: .regularExpression) != nil {
            throw BackendError("手机拒绝访问或连接已断开")
        }
        return result
    }

    private func text(_ arguments: [String], timeout: TimeInterval, limit: Int,
                      sample: (() -> Void)? = nil) throws -> String {
        let data = try run(arguments, timeout: timeout, limit: limit, sample: sample)
        guard let output = String(data: data, encoding: .utf8) else { throw BackendError("设备响应格式无效") }
        return output
    }

    func usbTargets() throws -> [String] {
        let output = try text(["list", "targets", "-v"], timeout: 15, limit: 64 * 1024)
        return Array(Set(output.components(separatedBy: .newlines).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[1] == "USB", fields[2] == "Connected",
                  Self.serialIsSafe(String(fields[0])) else { return nil }
            return String(fields[0])
        })).sorted()
    }

    func shell(serial: String, command: String, timeout: TimeInterval = 60,
               limit: Int = 64 * 1024 * 1024) throws -> String {
        try text(self.command(serial, ["shell", command]), timeout: timeout, limit: limit)
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    @discardableResult
    func transfer(serial: String, arguments: [String], timeout: TimeInterval = 300) throws -> String {
        guard arguments.count == 4, arguments[0] == "file", ["send", "recv"].contains(arguments[1]) else {
            throw BackendError("文件传输参数无效")
        }
        let upload = arguments[1] == "send"
        let local = URL(fileURLWithPath: arguments[upload ? 2 : 3])
        let remote = arguments[upload ? 3 : 2]
        var lastSample = Date.distantPast
        let sampler: () -> Void = { [self] in
            guard progress != nil, Date().timeIntervalSince(lastSample) >= (upload ? 1.2 : 0.5) else { return }
            lastSample = Date()
            if upload {
                guard let size = try? shell(serial: serial, command: "stat -c %s \(Self.quote(remote))", timeout: 2, limit: 1024),
                      let bytes = Int64(size.trimmingCharacters(in: .whitespacesAndNewlines)), bytes >= 0 else { return }
                report(bytes)
            } else if let values = try? FileManager.default.attributesOfItem(atPath: local.path),
                      let number = values[.size] as? NSNumber { report(number.int64Value) }
        }
        let output = try text(command(serial, arguments), timeout: timeout, limit: 64 * 1024,
                              sample: progress == nil ? nil : sampler)
        if let values = try? FileManager.default.attributesOfItem(atPath: local.path),
           let number = values[.size] as? NSNumber { completed(number.int64Value) }
        return output
    }

    private static func clean(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "null" || text.hasPrefix("[Fail]") ? "" : String(text.prefix(256))
    }

    func identity(serial: String) throws -> Identity {
        let script = "printf 'SM1\\n'; param get const.product.brand; param get const.product.devicetype; "
            + "param get const.product.name; param get const.product.model; "
            + "param get const.product.software.version; printf 'SM2\\n'"
        var lines = (try? shell(serial: serial, command: script, timeout: 10, limit: 8 * 1024))?
            .components(separatedBy: .newlines).map(Self.clean) ?? []
        while lines.last == "" { lines.removeLast() }
        if lines.count != 7 || lines[0] != "SM1" || lines[6] != "SM2" {
            try check()
            func parameter(_ key: String) -> String {
                Self.clean((try? shell(serial: serial, command: "param get \(key)", timeout: 5, limit: 1024)) ?? "")
            }
            let brand = parameter("const.product.brand")
            let type = parameter("const.product.devicetype")
            let name = parameter("const.product.name")
            let model = parameter("const.product.model")
            let version = parameter("const.product.software.version")
            try check()
            return Identity(brand: brand, type: type, name: name.isEmpty ? model : name,
                            model: model, version: version,
                            supported: Self.serialIsSafe(serial) && brand.caseInsensitiveCompare("HUAWEI") == .orderedSame
                                && type.caseInsensitiveCompare("phone") == .orderedSame)
        }
        let brand = lines[1], type = lines[2]
        return Identity(brand: brand, type: type, name: lines[3].isEmpty ? lines[4] : lines[3],
                        model: lines[4], version: lines[5],
                        supported: Self.serialIsSafe(serial) && brand.caseInsensitiveCompare("HUAWEI") == .orderedSame
                            && type.caseInsensitiveCompare("phone") == .orderedSame)
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let range = Range(matches[0].range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    func focus(serial: String) throws -> Focus {
        let summary = try shell(serial: serial, command: "hidumper -s WindowManagerService -a '-a'", timeout: 4, limit: 256 * 1024)
        guard let id = Self.capture("Focus window:\\s*(\\d+)", in: summary) else { return .unknown }
        let rows = summary.components(separatedBy: .newlines).filter {
            let fields = $0.split(whereSeparator: \.isWhitespace)
            return fields.count > 7 && fields[3] == id
        }
        guard rows.count == 1 else { return .unknown }
        let app = rows[0].lowercased()
        if app.contains("wechat") || app.contains("tencent.mm") || app.contains("微信") { return .protected }
        if app.contains("screenlock") || app.contains("lockscreen") || app.contains("keyguard") { return .locked }
        let detail = try shell(serial: serial, command: "hidumper -s WindowManagerService -a '-w \(id)'", timeout: 4, limit: 256 * 1024)
        guard Self.capture("(?m)^\\h*WinId:\\h*(\\d+)\\h*$", in: detail) == id,
              let value = Self.capture("(?im)^\\h*isPrivacyMode:\\h*(true|false)\\h*$", in: detail) else { return .unknown }
        return value.lowercased() == "true" ? .protected : .ready
    }

    func withReadyBlock(serial: String, script: String, receiver: () throws -> Void) throws {
        let (process, pipe) = try start(command(serial, ["shell", script]))
        defer { reap(process) }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, flags) }
        var line = Data()
        let deadline = Date().addingTimeInterval(8)
        while !line.contains(10) {
            try check()
            if Date() >= deadline || !process.isRunning { throw BackendError("未收到设备响应") }
            var byte: UInt8 = 0
            let count = Darwin.read(fd, &byte, 1)
            if count == 1 {
                guard line.count < 256 else { throw BackendError("设备响应格式无效") }
                line.append(byte)
            } else if count == 0 { throw BackendError("未收到设备响应") }
            else if errno == EAGAIN || errno == EINTR {
                var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = poll(&item, 1, 50)
            } else { throw BackendError("设备连接已断开") }
        }
        guard String(data: line, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "SM_READY" else {
            throw BackendError("文件已更改或无法读取，请刷新后重试")
        }
        try receiver()
        try check()
    }
}
