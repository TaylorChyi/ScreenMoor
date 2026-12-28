import Foundation

@main
struct NativeMirrorDeviceTest {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("screenmoor-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hdc = directory.appendingPathComponent("hdc")
        let sdk = directory.appendingPathComponent("sdk")
        let calls = directory.appendingPathComponent("calls")
        let slow = directory.appendingPathComponent("slow")
        let started = directory.appendingPathComponent("started")
        let hang = directory.appendingPathComponent("hang")
        let legacy = directory.appendingPathComponent("legacy")
        let ambiguous = directory.appendingPathComponent("ambiguous")
        let hdcScript = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(calls.path)'
        if [ "$1 $2 $3" = 'list targets -v' ]; then
          printf 'SERIAL123 USB Connected\\n'
          if [ -e '\(hang.path)' ]; then exec 1>&- 2>&-; sleep 7; fi
          exit 0
        fi
        if [ -e '\(slow.path)' ] && [ "${4#*inputText}" != "$4" ]; then
          : > '\(started.path)'
          sleep 5
        fi
        if [ -e '\(legacy.path)' ]; then
          case "$4" in *DisplayManagerService*) exit 0 ;; *SP_daemon*) printf 'activeMode: 980x980\\n'; exit 0 ;; esac
        fi
        if [ -e '\(ambiguous.path)' ]; then
          case "$4" in *DisplayManagerService*) printf 'Bounds<L,T,W,H>: 0, 0, 980, 980,\\nBounds<L,T,W,H>: 0, 0, 1320, 2120,\\n'; exit 0 ;; *SP_daemon*) printf 'activeMode: 980x980\\n'; exit 0 ;; esac
        fi
        case "$4" in
          *DisplayManagerService*) printf 'Bounds<L,T,W,H>: 0, 0, 1272, 2860\\n' ;;
          *WindowManagerService*19*) printf 'WinId: 19\\nisPrivacyMode: false\\n' ;;
          *WindowManagerService*'-a'*) printf 'Focus window: 19\\ncom.demo 1 2 19 4 5 6 7\\n' ;;
          *pasteboard_service*) printf 'MIME: text/plain\\nhello device\\n' ;;
        esac
        """
        try hdcScript.write(to: hdc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        let sdkScript = """
        #!/bin/sh
        [ "$1" = '--mirror-sdk' ] || exit 2
        IFS= read -r line || exit 1
        printf '%s\\n' "$line" > '\(directory.appendingPathComponent("open").path)'
        printf '\\002\\000\\000\\000\\000'
        printf '\\001\\000\\000\\000\\003abc'
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> '\(directory.appendingPathComponent("controls").path)'
          case "$line" in *'"op":"close"'*) sleep 0.2; exit 0 ;; esac
        done
        """
        try sdkScript.write(to: sdk, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sdk.path)
        let device = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, sdk: sdk)
        let folded = """
        old event: outside 980
        ----- Screen ID: 7 -----
        DisplayId: 7
        SourceMode: 1
        ScreenType: 2
        Bounds<L,T,W,H>: 0, 0, 980, 980,
        ----- Screen ID: 0 -----
        DisplayId: 0
        SourceMode: 0
        ScreenType: 1
        ScreenPowerState: 0
        MainDisplayIdOfGroup 0
        Bounds<L,T,W,H>: 0, 0, 2120, 1320,
        ----- Display ID: 0 -----
        Bounds<L,T,W,H>: 0, 0, 980, 980,
        """
        precondition(NativeMirrorDevice.parseDisplaySize(folded) == .init(width: 1320, height: 2120))
        precondition(NativeMirrorDevice.parseDisplaySize(folded.replacingOccurrences(of: "2120, 1320", with: "980, 980")) == .init(width: 980, height: 980))
        precondition(NativeMirrorDevice.parseDisplaySize("Bounds<L,T,W,H>: 0, 0, 980, 980,\nBounds<L,T,W,H>: 0, 0, 1320, 2120,") == nil)
        precondition(NativeMirrorDevice.parseDisplaySize("Bounds<L,T,W,H>: 0, 0, 0, 980,") == nil)
        precondition(NativeMirrorDevice.parseLegacySize("activeMode: 1272x2860") == .init(width: 1272, height: 2860))
        precondition(NativeMirrorDevice.parseLegacySize("activeMode: 0x2860") == nil)
        try device.verifySingleUSB()
        let size = try device.displaySize(), privacy = try device.privacyState(), clipboard = try device.readClipboard()
        precondition(size == .init(width: 1272, height: 2860))
        precondition(size.encoderScale == 2)
        precondition(size.aligns(with: .init(width: 1430, height: 636)))
        precondition(!size.aligns(with: .init(width: 980, height: 980)))
        precondition(NativeMirrorDevice.Size(width: 1440, height: 2160).encoderScale == 1)
        precondition(NativeMirrorDevice.Size(width: 1440, height: 4321).encoderScale == 3)
        try Data().write(to: legacy)
        let legacySize = try device.displaySize()
        precondition(legacySize == .init(width: 980, height: 980))
        try FileManager.default.removeItem(at: legacy)
        try Data().write(to: ambiguous)
        do { _ = try device.displaySize(); preconditionFailure("ambiguous panel accepted") }
        catch NativeMirrorDevice.Failure.invalidResponse { }
        try FileManager.default.removeItem(at: ambiguous)
        let currentCalls = try String(contentsOf: calls, encoding: .utf8)
        precondition(privacy == .ready, "privacy \(privacy), calls: \(currentCalls)")
        precondition(clipboard == "hello device")
        try device.sendKey(.copy)
        try device.sendKey(.cut)
        try device.inputText("A", x: 12, y: 20)
        try device.inputText("?", x: 12, y: 20)
        try device.inputText("7", x: 12, y: 20)
        try device.inputText("a'b\nfoo\n", x: 12, y: 20)
        try device.inputText(String(repeating: "中", count: 2001), x: 12, y: 20)
        let log = try String(contentsOf: calls, encoding: .utf8)
        precondition(log.contains("-d 2072 -d 2019"))
        precondition(log.contains("-d 2072 -d 2040"))
        precondition(log.contains("-d 2047 -d 2017 -u 2017 -u 2047"))
        precondition(log.contains("-d 2047 -d 2064 -u 2064 -u 2047"))
        precondition(log.contains("-d 2007 -u 2007"))
        precondition(log.components(separatedBy: "uitest uiInput inputText 12 20").count == 5)
        precondition(log.contains("a'\\''b"))
        precondition(log.components(separatedBy: "-d 2054").count == 3)
        try Data().write(to: slow)
        let cancelled = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do { try device.inputText(String(repeating: "中", count: 2001), x: 12, y: 20) }
            catch NativeMirrorDevice.Failure.cancelled { cancelled.signal() }
            catch { }
        }
        let cancellationDeadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: started.path) && Date() < cancellationDeadline { usleep(10_000) }
        precondition(FileManager.default.fileExists(atPath: started.path))
        device.cancelCommands()
        precondition(cancelled.wait(timeout: .now() + 2) == .success)
        try FileManager.default.removeItem(at: slow)
        try Data().write(to: hang)
        let timeoutStart = Date()
        do { try device.verifySingleUSB(); preconditionFailure("closed pipe accepted") }
        catch NativeMirrorDevice.Failure.timedOut { precondition(Date().timeIntervalSince(timeoutStart) < 6.5) }
        try FileManager.default.removeItem(at: hang)
        let ready = DispatchSemaphore(value: 0), packet = DispatchSemaphore(value: 0)
        try device.startVideo(onPacket: { data in
            if data == Data("abc".utf8) { packet.signal() }
        }, onReady: { ready.signal() }, onError: { _ in })
        precondition(ready.wait(timeout: .now() + 3) == .success)
        precondition(packet.wait(timeout: .now() + 3) == .success)
        try device.sendTouch(op: .down, x: 4, y: 5)
        try device.sendTouch(op: .move, x: 4, y: 20)
        try device.sendTouch(op: .move, x: 4, y: 23)
        try device.sendTouch(op: .up, x: 4, y: 23)
        try device.sendTouch(op: .down, x: 4, y: 70)
        try device.sendTouch(op: .up, x: 4, y: 45)
        try device.sendTouch(op: .up, x: 4, y: 45)
        try device.sendTouch(op: .down, x: 4, y: 80)
        try device.requestKeyframe()
        try device.setOrientation(.horizontal)
        let stops = DispatchGroup()
        for _ in 0..<2 {
            stops.enter()
            DispatchQueue.global().async { device.stopVideo(); stops.leave() }
        }
        precondition(stops.wait(timeout: .now() + 3) == .success)
        try device.startVideo(panel: size, onPacket: { _ in }, onReady: {}, onError: { _ in })
        device.stopVideo()
        let controls = try String(contentsOf: directory.appendingPathComponent("controls"), encoding: .utf8)
        let touches = try controls.split(separator: "\n").compactMap { line -> String? in
            let control = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard let op = control?["op"] as? String, let y = control?["y"] as? Int else { return nil }
            return "\(op) \(y)"
        }
        precondition(touches == ["down 5", "move 20", "move 23", "up 23",
                                 "down 70", "move 45", "up 45", "down 80", "up 80"])
        let open = try String(contentsOf: directory.appendingPathComponent("open"), encoding: .utf8)
        let opened = try JSONSerialization.jsonObject(with: Data(open.utf8)) as? [String: Any]
        precondition(opened?["scale"] as? Int == 2)
        precondition(opened?["serial"] as? String == "SERIAL123")
        precondition(opened?["hdc"] as? String == hdc.path)
        print("NativeMirrorDevice synthetic HDC and SDK PASS")
    }
}
