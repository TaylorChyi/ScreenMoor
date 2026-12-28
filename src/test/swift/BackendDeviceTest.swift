import Foundation

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    func append(_ value: Int64) { lock.lock(); values.append(value); lock.unlock() }
    var last: Int64? { lock.lock(); defer { lock.unlock() }; return values.last }
}

#if !BACKEND_SUITE
@main
#endif
struct BackendDeviceTest {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("screenmoor-backend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let hdc = root.appendingPathComponent("hdc")
        let protected = root.appendingPathComponent("protected")
        let duplicate = root.appendingPathComponent("duplicate")
        let started = root.appendingPathComponent("started")
        let calls = root.appendingPathComponent("calls")
        let local = root.appendingPathComponent("received")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(calls.path)'
        if [ "$1 $2 $3" = 'list targets -v' ]; then
          printf 'SERIAL123 USB Connected\\nNETWORK55 TCP Connected\\nSERIAL123 USB Connected\\n'
          exit 0
        fi
        if [ "$3" = file ] && [ "$4" = recv ]; then
          printf 'hello' > "$6"
          exit 0
        fi
        case "$4" in
          *'SM1'*'const.product.brand'*) printf 'SM1\\nHUAWEI\\nphone\\nPura\\nABC\\n7.0\\nSM2\\n' ;;
          *WindowManagerService*'19'*)
            if [ -e '\(duplicate.path)' ]; then printf 'WinId: 19\\nisPrivacyMode: true\\nisPrivacyMode: false\\n';
            elif [ -e '\(protected.path)' ]; then printf 'WinId: 19\\nisPrivacyMode: true\\n';
            else printf 'WinId: 19\\nisPrivacyMode: false\\n'; fi ;;
          *WindowManagerService*) printf 'Focus window: 19\\ncom.demo 1 2 19 4 5 6 7\\n' ;;
          *'SM_READY'*) printf 'SM_READY\\n'; sleep 5 ;;
          *'SM_BAD'*) printf 'NOT_READY\\n' ;;
          *disconnect*) exit 3 ;;
          *sleep*) sleep 3 ;;
          *slow*) : > '\(started.path)'; sleep 5 ;;
          *large*) i=0; while [ "$i" -lt 100 ]; do printf '0123456789'; i=$((i+1)); done ;;
          *fail*) printf '[Fail] denied\\n'; exit 0 ;;
          *) printf 'ok\\n' ;;
        esac
        """
        try script.write(to: hdc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        let box = ProgressBox()
        let backend = BackendDevice(hdc: hdc, progress: { box.append($0) })
        let targets = try backend.usbTargets()
        precondition(targets == ["SERIAL123"])
        let identity = try backend.identity(serial: "SERIAL123")
        precondition(identity.supported && identity.brand == "HUAWEI" && identity.type == "phone")
        let readyFocus = try backend.focus(serial: "SERIAL123")
        precondition(readyFocus == .ready)
        try Data().write(to: protected)
        let protectedFocus = try backend.focus(serial: "SERIAL123")
        precondition(protectedFocus == .protected)
        try FileManager.default.removeItem(at: protected)
        try Data().write(to: duplicate)
        let ambiguousFocus = try backend.focus(serial: "SERIAL123")
        precondition(ambiguousFocus == .unknown)
        try FileManager.default.removeItem(at: duplicate)
        let hello = try backend.shell(serial: "SERIAL123", command: "hello")
        precondition(hello == "ok\n")
        do { _ = try backend.shell(serial: "SERIAL123", command: "large", limit: 100); preconditionFailure("size limit") }
        catch is BackendError { }
        do { _ = try backend.shell(serial: "SERIAL123", command: "fail"); preconditionFailure("HDC failure") }
        catch is BackendError { }
        do { _ = try backend.shell(serial: "SERIAL123", command: "disconnect"); preconditionFailure("disconnect") }
        catch is BackendError { }
        let timeoutStart = Date()
        do { _ = try backend.shell(serial: "SERIAL123", command: "sleep", timeout: 0.2); preconditionFailure("timeout") }
        catch is BackendError { precondition(Date().timeIntervalSince(timeoutStart) < 1.5) }
        do { try backend.withReadyBlock(serial: "SERIAL123", script: "SM_BAD") { preconditionFailure("receiver called") }
            preconditionFailure("invalid ready marker") }
        catch is BackendError { }
        try backend.withReadyBlock(serial: "SERIAL123", script: "SM_READY") {
            try backend.transfer(serial: "SERIAL123", arguments: ["file", "recv", "/remote/example", local.path])
        }
        let received = try Data(contentsOf: local)
        precondition(received == Data("hello".utf8))
        precondition(box.last == 5)
        backend.report(3)
        backend.completed(2)
        precondition(box.last == 7)
        backend.cancel()
        precondition(backend.cancelled)
        do { try backend.check(); preconditionFailure("cancel") } catch is BackendError { }
        do { _ = try backend.usbTargets(); preconditionFailure("cancelled USB") } catch is BackendError { }
        let running = BackendDevice(hdc: hdc)
        let cancelledRun = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do { _ = try running.shell(serial: "SERIAL123", command: "slow", timeout: 10) }
            catch is BackendError { cancelledRun.signal() }
            catch { }
        }
        let startDeadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: started.path) && Date() < startDeadline { usleep(10_000) }
        precondition(FileManager.default.fileExists(atPath: started.path))
        running.cancel()
        precondition(cancelledRun.wait(timeout: .now() + 2) == .success)
        print("BackendDevice synthetic process, USB, identity, focus, transfer, progress and cancellation PASS")
    }
}
