import Foundation
import Darwin

/// A fresh pair of pipes and a unique identifier per capture. Old messages
/// cannot affect a newly connected device, even if it has the same serial.
final class BackendMirror: @unchecked Sendable {
    enum Event: Sendable {
        case state(String)
        case stats(Int64, Int64, String)
        case drop([String], Bool)
        case choice(Int64, String, Bool)

        private struct Wire: Decodable {
            let event: String
            let state, backend: String?
            let decoded, dropped: Int64?
            let paths: [String]?
            let gallery: Bool?
            let token: Int64?
            let choice: String?
            let all: Bool?
        }

        static func parse(_ data: Data) throws -> Event {
            let message = try JSONDecoder().decode(Wire.self, from: data)
            switch message.event {
            case "state":
                if let name = message.state, ["connecting", "streaming", "locked", "protected",
                    "unknown", "failed", "no_video"].contains(name) { return .state(name) }
            case "stats":
                if let count = message.decoded, count >= 0, let loss = message.dropped, loss >= 0,
                   let name = message.backend, (1...64).contains(name.utf8.count),
                   name.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90)
                       || ($0 >= 97 && $0 <= 122) || [43, 45, 46, 95].contains($0) }) {
                    return .stats(count, loss, name)
                }
            case "drop":
                if let paths = message.paths, let gallery = message.gallery, (1...4096).contains(paths.count),
                   paths.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) { return .drop(paths, gallery) }
            case "choice":
                if let token = message.token, let choice = message.choice, let all = message.all,
                   ["stop", "keep", "skip"].contains(choice) ||
                    (choice.hasPrefix("name:") && choice.utf8.count <= 4096) {
                    return .choice(token, choice, all)
                }
            default: break
            }
            throw BackendError("投屏服务响应无效")
        }
    }

    let id = UUID()
    let automatic: Bool
    private let process = Process()
    private let control = Pipe()
    private let events = Pipe()
    private let writes = DispatchQueue(label: "screenmoor.mirror.commands")
    private let slots = DispatchSemaphore(value: 32)
    // Access only from the workspace queue.
    private(set) var stopping = false

    init(automatic: Bool) { self.automatic = automatic }

    func start(binary: URL, hdc: URL, serial: String, dark: Bool, english: Bool,
               onEvent: @escaping @Sendable (Event) -> Void,
               ended: @escaping @Sendable (Bool) -> Void) throws {
        process.executableURL = binary
        process.arguments = ["--session"]
        process.standardInput = control
        process.standardOutput = events
        process.standardError = FileHandle.nullDevice
        try process.run()
        send(["op": "open", "serial": serial, "hdc": hdc.path, "automatic": automatic,
              "dark": dark, "english": english])
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var valid = true
            do {
                try BackendChannel.lines(events.fileHandleForReading, limit: 2_000_000) { data in
                    onEvent(try Event.parse(data))
                }
            } catch {
                valid = false
                if process.isRunning { process.terminate() }
            }
            // Closing stdout is a terminal event even if a faulty child never exits.
            let deadline = DispatchTime.now() + 4
            while process.isRunning && .now() < deadline { usleep(20_000) }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                let grace = DispatchTime.now() + 2
                while process.isRunning && .now() < grace { usleep(20_000) }
            }
            // Foundation reaps the child. waitUntilExit() may pump a different
            // run loop from the queue that launched it and never return.
            let clean = valid && !process.isRunning && process.terminationStatus == 0
            writes.sync { try? control.fileHandleForWriting.close() }
            try? events.fileHandleForReading.close()
            ended(clean)
        }
    }

    func send(_ command: [String: Any]) {
        guard !stopping else { return }
        guard let packet = try? BackendChannel.packet(command), packet.count <= 65536,
              slots.wait(timeout: .now()) == .success else { stop(); return }
        writes.async { [self] in
            defer { slots.signal() }
            do { try control.fileHandleForWriting.write(contentsOf: packet) }
            catch { try? control.fileHandleForWriting.close() }
        }
    }

    func stop() {
        guard !stopping else { return }
        stopping = true
        writes.async { [self] in
            try? control.fileHandleForWriting.write(contentsOf: Data("{\"op\":\"close\"}\n".utf8))
            try? control.fileHandleForWriting.close()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let process = self?.process, process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }
}
