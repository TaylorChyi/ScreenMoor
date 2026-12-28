import Foundation

@main
struct NativeMirrorFallbackTest {
    static let jpeg = Data([255, 216, 255, 224, 12, 0, 255, 217])

    static func main() throws {
        let bytes = jpeg.base64EncodedData()
        let decoded = try NativeMirrorFallback.decode(bytes + Data([13, 10]))
        precondition(decoded == jpeg)
        for bad in [Data(), Data("error".utf8), bytes.dropLast(), jpeg.dropLast().base64EncodedData(),
                    Data(repeating: 1, count: 12 * 1024 * 1024)] {
            do { _ = try NativeMirrorFallback.decode(bad); preconditionFailure() }
            catch NativeMirrorFallback.Failure.invalidImage {}
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let packet = DispatchSemaphore(value: 0), beat = DispatchSemaphore(value: 0)
        let failure = DispatchSemaphore(value: 0)
        let id = UUID()
        let source = NativeMirrorFallback(id: id) { command, limit in
            precondition(limit < 12 * 1024 * 1024)
            return try simulate(command, id: id, root: root, fail: false)
        }
        try source.start(onPacket: { data in
            precondition(data == jpeg)
            packet.signal()
        }, onHeartbeat: { beat.signal() }, onError: { failure.signal() })
        precondition(packet.wait(timeout: .now() + 3) == .success)
        precondition(beat.wait(timeout: .now() + 3) == .success)
        source.stop()
        source.stop()
        precondition(packet.wait(timeout: .now()) == .timedOut)
        precondition(failure.wait(timeout: .now()) == .timedOut)
        do { try source.start(onPacket: { _ in }, onError: {}); preconditionFailure() }
        catch NativeMirrorFallback.Failure.alreadyStarted {}

        let failed = NativeMirrorFallback(id: id) { command, _ in
            try simulate(command, id: id, root: root, fail: true)
        }
        try failed.start(onPacket: { _ in preconditionFailure() }, onError: { failure.signal() })
        precondition(failure.wait(timeout: .now() + 3) == .success)
        failed.stop()

        let started = DispatchSemaphore(value: 0)
        let slow = NativeMirrorFallback { _, _ in
            started.signal()
            Thread.sleep(forTimeInterval: 0.1)
            return bytes
        }
        try slow.start(onPacket: { _ in preconditionFailure() }, onError: { preconditionFailure() })
        precondition(started.wait(timeout: .now() + 2) == .success)
        slow.stop()

        let probe = NativeMirrorFallback { _, _ in bytes }
        try probe.start(singleFrame: true, onPacket: { _ in packet.signal() },
                        onHeartbeat: { preconditionFailure() }, onError: { preconditionFailure() })
        precondition(packet.wait(timeout: .now() + 1) == .success)
        precondition(packet.wait(timeout: .now() + 0.35) == .timedOut)
        probe.stop()
        print("Snapshot transport, immediate unlink, failure cleanup, static frames, cancellation and probe passed")
    }

    // Exercise the actual shell script inside a private directory with synthetic bytes.
    static func simulate(_ command: String, id: UUID, root: URL, fail: Bool) throws -> Data {
        let task = Process(), output = Pipe()
        let dir = NativeMirrorFallback.directory(id)
        precondition(command.contains(dir))
        let script = command.replacingOccurrences(of: "/data/local/tmp", with: ".")
        precondition(!script.contains("/data/"))
        let mocks = """
        df() { echo 'disk 1 2 64000 1% .'; }
        timeout() {
            test "$1 $2 $3" = '3 snapshot_display -f' || exit 1
            printf '%s' '\(jpeg.base64EncodedString())' | /usr/bin/base64 -D > "$4"
            return \(fail ? 1 : 0)
        }
        base64() {
            test ! -e './\(URL(fileURLWithPath: dir).lastPathComponent)' || exit 4
            /usr/bin/base64
        }
        """
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.currentDirectoryURL = root
        task.arguments = ["-c", mocks + "\n" + script]
        task.standardOutput = output
        try task.run()
        task.waitUntilExit()
        precondition(task.terminationStatus == (fail ? 1 : 0))
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(contents.isEmpty)
        return output.fileHandleForReading.readDataToEndOfFile()
    }
}
