import Foundation
import ImageIO
import CoreGraphics

@main
struct NativeMirrorSessionTest {
    @MainActor static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--probe"] {
            MirrorApp.main()
            return
        }
        try checkShots()
        try integration()
        var panel = MirrorPanel()
        panel.change(to: .init(width: 490, height: 490))
        panel.accept(.init(width: 980, height: 980), for: panel.revision)
        precondition(panel.pixels == .init(width: 980, height: 980))
        let cover = panel.revision
        panel.change(to: .init(width: 756, height: 1216))
        panel.accept(.init(width: 980, height: 980), for: panel.revision)
        precondition(panel.pixels == nil)
        panel.accept(.init(width: 1320, height: 2120), for: panel.revision)
        precondition(panel.pixels == .init(width: 1320, height: 2120))
        panel.change(to: .init(width: 1216, height: 756))
        precondition(panel.pixels == .init(width: 2120, height: 1320))
        panel.change(to: .init(width: 490, height: 490))
        panel.accept(.init(width: 980, height: 980), for: cover)
        precondition(panel.pixels == nil)
        panel.change(to: .init(width: 1592, height: 1116))
        panel.accept(.init(width: 2232, height: 3184), for: panel.revision)
        precondition(panel.pixels == .init(width: 3184, height: 2232))
        var life = MirrorLifecycle()
        precondition(life.check(.unknown, at: 0) == .cover("unknown"))
        precondition(life.check(.locked, at: 2) == .cover("locked"))
        precondition(life.check(.protected, at: 4) == .cover("protected"))
        precondition(!life.capturing)
        precondition(life.check(.ready, at: 6) == .start)
        precondition(life.check(.ready, at: 15) == .wait)
        precondition(life.check(.ready, at: 16) == .keyframe)
        precondition(life.check(.ready, at: 22) == .restart)
        precondition(life.check(.ready, at: 23) == .wait)
        precondition(life.check(.ready, at: 24) == .start)
        precondition(life.interrupted(at: 25) == .restart)
        precondition(life.check(.ready, at: 29) == .start)
        precondition(life.interrupted(at: 30) == .fail)
        precondition(life.check(.ready, at: 120) == .wait)
        precondition(life.check(.locked, at: 121) == .cover("locked"))
        precondition(life.check(.ready, at: 122) == .start)
        life.frame(at: 130)
        precondition(life.check(.ready, at: 141) == .wait)
        precondition(life.check(.ready, at: 142) == .keyframe)
        life.frame(at: 143)
        precondition(life.check(.ready, at: 149) == .wait)
        for t in 150..<10150 {
            precondition(life.check(.unknown, at: Double(t)) == .cover("unknown"))
            life.frame(at: Double(t))
            precondition(!life.capturing)
            precondition(life.check(.ready, at: Double(t)) == .start)
        }
        let conflict = try JSONDecoder().decode(MirrorCommand.self,
            from: Data(#"{"op":"conflict","token":27,"name":"example.txt","multiple":true}"#.utf8))
        precondition(conflict.token == 27 && conflict.multiple == true)
        print("Native mirror lifecycle passed, including 10,000 privacy transitions")
    }

    static func checkShots() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ScreenMoor-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let context = CGContext(data: nil, width: 79, height: 31, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 79, height: 31))
        let image = context.makeImage()!
        let first = try NativeMirrorSession.saveShot(image, in: dir)
        let second = try NativeMirrorSession.saveShot(image, in: dir)
        precondition(first != second && fm.fileExists(atPath: second.path))
        let source = CGImageSourceCreateWithURL(first as CFURL, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(decoded.width == image.width && decoded.height == image.height)
    }

    /// Exercise the actual helper process with the same private pipe and launcher names as the bundle.
    /// Only this test binary can produce the synthetic phone stream.
    static func integration() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ScreenMoor-test-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let binary = root.appendingPathComponent("ScreenMoorMirror")
        try fm.copyItem(at: Bundle.main.executableURL!, to: binary)
        let hdc = root.appendingPathComponent("hdc")
        let sdk = root.appendingPathComponent("ScreenMoorCore")
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        if [ "$1" = "list" ]; then
            echo "DEMO12345 USB Connected"
        else
            case "$4" in
                *DisplayManagerService*) echo 'Bounds<L,T,W,H>: 0, 0, 160, 96' ;;
                *'-w 17'*) echo 'WinId: 17'; echo "isPrivacyMode: $(cat covered)" ;;
                *WindowManagerService*) echo 'Focus window: 17'; echo 'com.demo 1 2 17 4 5 6 7' ;;
                *) exit 1 ;;
            esac
        fi
        """.write(to: hdc, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        [ "$1" = "--mirror-sdk" ] || exit 2
        cd "$(dirname "$0")"
        read -r config || exit 3
        echo open >> lifetime
        cat frame
        while read -r command; do
          case "$command" in *close*) break ;; esac
        done
        echo close >> lifetime
        """.write(to: sdk, atomically: true, encoding: .utf8)
        for tool in [hdc, sdk] {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        }
        let bytes = NativeMirrorVideoTest.landscape + NativeMirrorVideoTest.pps + NativeMirrorVideoTest.wide
        let length = withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) }
        try (Data([2,0,0,0,0,1]) + length + bytes).write(to: root.appendingPathComponent("frame"))
        let covered = root.appendingPathComponent("covered")
        try Data("true".utf8).write(to: covered)
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = binary
        child.arguments = ["--probe"]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let config = try JSONSerialization.data(withJSONObject: ["op":"open","serial":"DEMO12345","hdc":hdc.path])
        try input.fileHandleForWriting.write(contentsOf: config + Data([10]))
        let fd = output.fileHandleForReading.fileDescriptor
        var line = Data()
        var states: [String] = []
        var decoded: [Int] = []
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, child.isRunning, states.filter({ $0 == "streaming" }).count < 2 {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 100) > 0 else { continue }
            var byte: UInt8 = 0
            guard Darwin.read(fd, &byte, 1) == 1 else { break }
            if byte != 10 { line.append(byte); continue }
            let event = try JSONSerialization.jsonObject(with: line) as! [String: Any]
            line.removeAll()
            if let frames = event["decoded"] as? Int { decoded.append(frames) }
            if let state = event["state"] as? String {
                states.append(state)
                if state == "protected" || state == "streaming" {
                    try Data((state == "protected" ? "false" : "true").utf8).write(to: covered, options: .atomic)
                }
            }
        }
        try input.fileHandleForWriting.close()
        let until = Date().addingTimeInterval(8)
        while child.isRunning && Date() < until { usleep(20_000) }
        precondition(!child.isRunning && child.terminationStatus == 0, "mirror must exit on EOF")
        precondition(states == ["protected","connecting","streaming","protected","connecting","streaming"], "states: \(states)")
        precondition(decoded == [1,2], "frame counts must survive a protected interval")
        let log = try String(contentsOf: root.appendingPathComponent("lifetime"), encoding: .utf8)
        precondition(log == "open\nclose\nopen\nclose\n", "no overlapping camera or device sessions")
        print("Native helper process, privacy, first frame, reconnect and EOF cleanup passed")
    }
}
