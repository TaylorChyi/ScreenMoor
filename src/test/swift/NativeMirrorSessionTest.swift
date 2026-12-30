import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

@main
struct NativeMirrorSessionTest {
    @MainActor static func main() throws {
        if CommandLine.arguments.dropFirst() == ["--probe"] {
            MirrorApp.main()
            return
        }
        let batch = MirrorTypingBatch(.backspace)
        for _ in 0..<3 { precondition(batch.append(.backspace)) }
        precondition(!batch.append(.backspace))
        precondition(batch.take().count == 4 && !batch.append(.backspace) && batch.take().isEmpty)
        let immediate = MirrorTypingBatch(.backspace)
        precondition(immediate.take().count == 1 && !immediate.append(.backspace))
        var recovery = MirrorStartupRecovery()
        precondition(recovery.begin(stalled: true))
        let listener = "123 1 shell S uitest start-daemon singleness\n123456\n0: 00000002 0 10000 1 1 678 @uitest_socket\nEND"
        recovery.previousIdle = MirrorDaemon(listener)
        precondition(recovery.begin(stalled: true))
        precondition(!recovery.begin(stalled: true) && recovery.previousIdle == nil)
        precondition(recovery.begin(stalled: false))
        precondition(!recovery.begin(stalled: false))
        var handoff = MirrorHandoff.starting
        handoff.firstPreview()
        let negotiation = handoff
        precondition(negotiation.waiting && negotiation.timeout == 8)
        precondition(handoff.encoderReady())
        precondition(handoff != negotiation && handoff.waiting && handoff.timeout == 4.25)
        handoff.firstPreview()
        precondition(!handoff.encoderReady() && handoff == .decoding)
        precondition(handoff.allowRender() && handoff.waiting && handoff.timeout == 1)
        handoff.firstPreview()
        precondition(!handoff.allowRender() && !handoff.encoderReady() && handoff == .rendering)
        handoff = .complete
        precondition(!handoff.encoderReady() && !handoff.waiting && handoff.timeout == nil)
        handoff = .starting
        precondition(handoff.encoderReady() && handoff.timeout == nil)
        handoff.firstPreview()
        precondition(handoff == .decoding)
        checkInputOrder()
        try checkShots()
        try integration(usingSDK: false)
        try integration(usingSDK: true)
        try integration(usingSDK: true, interruptUpgrade: true)
        try integration(usingSDK: false, stalledSDK: true)
        precondition(NativeMirrorSession.physicalPoint(x: 31, y: 51, width: 1320, rotated: false) == (31, 51))
        precondition(NativeMirrorSession.physicalPoint(x: 0, y: 0, width: 2120, rotated: true) == (0, 2119))
        precondition(NativeMirrorSession.physicalPoint(x: 2119, y: 1319, width: 2120, rotated: true) == (1319, 0))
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
        var cold = MirrorLifecycle()
        precondition(cold.check(.ready, at: 0, startingSDK: true) == .start)
        precondition(cold.check(.ready, at: 3.99) == .wait)
        precondition(cold.check(.protected, at: 4) == .cover("protected"))
        precondition(cold.check(.ready, at: 29, startingSDK: true) == .start)
        precondition(cold.check(.ready, at: 33) == .keyframe)
        precondition(cold.check(.ready, at: 35.9) == .wait)
        precondition(cold.check(.ready, at: 36) == .switchBackend)
        precondition(cold.check(.ready, at: 36.1) == .start)
        precondition(cold.interrupted(at: 37) == .restart)
        precondition(cold.check(.ready, at: 40.9) == .wait)
        precondition(cold.check(.ready, at: 41) == .start)
        precondition(cold.interrupted(at: 42) == .fail)
        precondition(cold.check(.locked, at: 43) == .cover("locked"))
        precondition(cold.check(.ready, at: 44, startingSDK: true) == .start)
        precondition(cold.interrupted(at: 44.5) == .switchBackend)
        precondition(cold.check(.protected, at: 44.6) == .cover("protected"))
        precondition(cold.check(.ready, at: 71, startingSDK: true) == .start)
        cold.frame(at: 72)
        precondition(cold.check(.ready, at: 83.9) == .wait)
        precondition(cold.check(.ready, at: 84) == .keyframe)
        precondition(cold.check(.ready, at: 90) == .restart)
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

    @MainActor private static func checkInputOrder() {
        let queues = MirrorInputQueues()
        let gestures = NativeMirrorGestures()
        let lifted = DispatchSemaphore(value: 0)
        let home = DispatchSemaphore(value: 0)
        gestures.onTouch = { name, _, _ in
            let op = NativeMirrorDevice.TouchOp(rawValue: name)!
            queues.touch(op) { if op == .up { lifted.signal() } }
        }
        for stillDragging in [false, true] {
            queues.touches.isSuspended = true
            gestures.handle(.touch("down", 0.7, 0.5), width: 320, height: 640)
            gestures.handle(.touch("move", 0.3, 0.5), width: 320, height: 640)
            if !stillDragging { gestures.handle(.touch("up", 0.3, 0.5), width: 320, height: 640) }
            gestures.cancel()
            queues.key {
                precondition(lifted.wait(timeout: .now()) == .success, "Home overtook the lift")
                home.signal()
            }
            gestures.handle(.touch("up", 0.3, 0.5), width: 320, height: 640)
            precondition(queues.touches.operationCount == 3, "One drag needs exactly one lift")
            queues.touches.isSuspended = false
            precondition(home.wait(timeout: .now() + 2) == .success)
        }

        queues.touches.isSuspended = true
        queues.touch(.up) { preconditionFailure("Cancelled lift ran") }
        queues.key { preconditionFailure("Cancelled Home ran") }
        queues.cancel()
        queues.key { home.signal() }
        precondition(home.wait(timeout: .now() + 2) == .success, "A new session waited on a stale lift")
        queues.touches.isSuspended = false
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
    static func integration(usingSDK: Bool, stalledSDK: Bool = false, interruptUpgrade: Bool = false) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ScreenMoor-test-" + UUID().uuidString + ".app")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let macos = root.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resources = root.appendingPathComponent("Contents/Resources", isDirectory: true)
        try fm.createDirectory(at: macos, withIntermediateDirectories: true)
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let binary = macos.appendingPathComponent("ScreenMoorMirror")
        try fm.copyItem(at: Bundle.main.executableURL!, to: binary)
        let info = ["CFBundleExecutable": "ScreenMoorMirror", "CFBundlePackageType": "APPL",
                    "ScreenMoorCapturePolicy": usingSDK || stalledSDK ? "sdk-first" : "native"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: root.appendingPathComponent("Contents/Info.plist"))
        if usingSDK || stalledSDK {
            let launcher = resources.appendingPathComponent("MirrorSDK/bin/ScreenMoorSDK")
            try fm.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
            let picture = NativeMirrorVideoTest.landscape + NativeMirrorVideoTest.pps + NativeMirrorVideoTest.wide
            try picture.write(to: root.appendingPathComponent("synthetic.h264"))
            try """
            #!/usr/bin/python3
            import json,os,pathlib,struct,sys
            assert sys.argv[1:]==['--mirror-sdk']
            root=pathlib.Path(__file__).parents[4]
            first=sys.stdin.readline()
            if not first: sys.exit(0)
            config=json.loads(first)
            if \(stalledSDK ? "True" : "False"):
                # Both channels forward successfully but neither delivers any data.
                with open(root/'attempts','a') as log: log.write(config['op']+'\\n')
                (pathlib.Path(os.environ['SCREENMOOR_PORT_DIR'])/'images-ready').touch()
                for line in sys.stdin:
                    if json.loads(line)['op']=='close': break
                sys.exit(0)
            if config['op']=='images':
                image=(root/'frame.jpg').read_bytes()
                interrupt=\(interruptUpgrade ? "True" : "False") and not (root/'interrupted').exists()
                if interrupt:
                    (root/'interrupted').touch()
                    (pathlib.Path(os.environ['SCREENMOOR_PORT_DIR'])/'images-ready').touch()
                    sys.stdout.buffer.write(struct.pack('>BI',6,0))
                sys.stdout.buffer.write(struct.pack('>BI',5,len(image))+image)
                sys.stdout.buffer.flush()
                for line in sys.stdin:
                    op=json.loads(line)['op']
                    if op=='close': break
                    if interrupt and op=='upgrade':
                        import time
                        time.sleep(.4)
                        sys.stdout.buffer.write(struct.pack('>BI',3,0))
                        sys.stdout.buffer.flush()
                        break
                sys.exit(0)
            assert config['op']=='open' and 'preview' not in config
            with open(root/'lifetime','a') as log: log.write('open\\n')
            frame=(root/'synthetic.h264').read_bytes()
            # The encoder is announced before it will accept an IDR.
            sys.stdout.buffer.write(struct.pack('>BI',2,0))
            sys.stdout.buffer.flush()
            requests=0
            for line in sys.stdin:
                op=json.loads(line)['op']
                if op=='close': break
                assert op=='keyframe'
                requests+=1
                if requests==2:
                    sys.stdout.buffer.write(struct.pack('>BI',1,len(frame))+frame)
                    sys.stdout.buffer.flush()
            # On a busy machine VT can still be decoding the second response
            # when the next scheduled IDR request arrives. One immediate
            # request and at most five scheduled retries are allowed.
            assert 2<=requests<=6, requests
            with open(root/'lifetime','a') as log: log.write('close\\n')
            """.write(to: launcher, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        }
        let hdc = root.appendingPathComponent("hdc")
        let capture = resources.appendingPathComponent("ScreenMoorCapture.so")
        let fakePhone = root.appendingPathComponent("fake-phone.py")
        try Data([1, 2, 3]).write(to: capture)
        let imageContext = CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        imageContext.setFillColor(red: 0.3, green: 0.7, blue: 0.9, alpha: 1)
        imageContext.fill(CGRect(x: 0, y: 0, width: 160, height: 96))
        let jpeg = NSMutableData()
        let encoder = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(encoder, imageContext.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(encoder))
        precondition((jpeg as Data).starts(with: [0xff, 0xd8]))
        try (jpeg as Data).write(to: root.appendingPathComponent("frame.jpg"))
        try """
        import socket,struct,sys
        port=int(sys.argv[1]); token=sys.argv[2].encode(); root=sys.argv[3]
        if len(token)!=32: sys.exit(5)
        sock=socket.create_connection(('127.0.0.1',port),timeout=5)
        sock.sendall(token)
        if sock.recv(1)!=b'\\x11': sys.exit(3)
        with open(root+'/lifetime','a') as log: log.write('open\\n')
        frame=open(root+'/frame.jpg','rb').read()
        sock.sendall(b'\\x02'+struct.pack('>I',0))
        sock.sendall(b'\\x01'+struct.pack('>I',len(frame))+frame)
        while True:
            op=sock.recv(1)
            if not op or op==b'\\x08': break
            if op in (b'\\x01',b'\\x02',b'\\x03'):
                remaining=8
                while remaining:
                    data=sock.recv(remaining)
                    if not data: sys.exit(4)
                    remaining-=len(data)
        with open(root+'/lifetime','a') as log: log.write('close\\n')
        sock.close()
        """.write(to: fakePhone, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        if [ "$1" = "list" ]; then
            echo "DEMO12345 USB Connected"
        else
            if [ "$3" = "file" ]; then echo 'File transfer finish'; exit 0; fi
            if [ "$3" = "rport" ]; then printf '%s' "${5#tcp:}" > port; echo 'Forwardport result:OK'; exit 0; fi
            if [ "$3" = "fport" ]; then echo 'Remove forward ruler success'; exit 0; fi
            case "$4" in *'rm -f /data/local/tmp/screenmoor-'*) echo removed; exit 0 ;; esac
            case "$4" in
                *'uitest start-daemon singleness'*)
                    set -- $4
                    while [ "$#" -gt 3 ]; do shift; done
                    /usr/bin/python3 './fake-phone.py' "$(cat port)" "$2" '.' >/dev/null 2>&1 &
                    exit 0 ;;
                *DisplayManagerService*) echo 'Bounds<L,T,W,H>: 0, 0, 160, 96' ;;
                *'-w 17'*) echo 'WinId: 17'; echo "isPrivacyMode: $(cat covered)" ;;
                *WindowManagerService*) echo 'Focus window: 17'; echo 'com.demo 1 2 17 4 5 6 7' ;;
                *) exit 1 ;;
            esac
        fi
        """.write(to: hdc, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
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
        var upgrades = 0
        var decoded: [Int] = []
        // A sleeping Mac cannot advance the fixture or its helper.
        let clock = SuspendingClock()
        let deadline = clock.now + .seconds(30)
        while clock.now < deadline, child.isRunning, (usingSDK ? upgrades < 2 : states.filter({ $0 == "streaming" }).count < 2) {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 100) > 0 else { continue }
            var byte: UInt8 = 0
            guard Darwin.read(fd, &byte, 1) == 1 else { break }
            if byte != 10 { line.append(byte); continue }
            let event = try JSONSerialization.jsonObject(with: line) as! [String: Any]
            line.removeAll()
            if event["event"] as? String == "preview" {
                precondition(states.last == "connecting" && event["decoded"] == nil)
                preconditionFailure("a live stream must not be reported as a still preview")
            }
            if let frames = event["decoded"] as? Int {
                let backend = event["backend"] as? String ?? ""
                if usingSDK && backend == "ImageIO-JPEG-SDK" {
                    precondition(states.last == "connecting")
                    decoded.append(frames)
                    continue
                }
                if usingSDK {
                    precondition(states.last == "streaming")
                    upgrades += 1
                    try Data("true".utf8).write(to: covered, options: .atomic)
                }
                precondition(usingSDK ? backend.hasPrefix("videotoolbox-") && backend.hasSuffix("-SDK")
                                      : backend == "ImageIO-JPEG", "Unexpected video path: \(backend)")
                decoded.append(frames)
            }
            if let state = event["state"] as? String {
                states.append(state)
                if state == "protected" || (!usingSDK && state == "streaming") {
                    try Data((state == "protected" ? "false" : "true").utf8).write(to: covered, options: .atomic)
                }
            }
        }
        try input.fileHandleForWriting.close()
        let until = clock.now + .seconds(8)
        while child.isRunning && clock.now < until { usleep(20_000) }
        precondition(!child.isRunning && child.terminationStatus == 0, "mirror must exit on EOF")
        let initial = stalledSDK ? ["protected", "connecting", "no_video"] :
            (interruptUpgrade ? ["protected", "connecting", "streaming"] : ["protected"])
        precondition(states == initial + ["connecting","streaming","protected","connecting","streaming"], "states: \(states)")
        if stalledSDK {
            let attempts = try String(contentsOf: root.appendingPathComponent("attempts"), encoding: .utf8)
            precondition(attempts == "images\nopen\n", "a silent service must not be initialised again")
            print("Silent SDK, single negotiation and failover to UiTest passed")
        }
        precondition(upgrades == (usingSDK ? 2 : 0))
        let expected = interruptUpgrade ? [1,2,3,4,5] : (usingSDK ? [1,2,3,4] : [1,2])
        precondition(decoded == expected, "frame counts must survive recovery and privacy changes: \(decoded)")
        let log = try String(contentsOf: root.appendingPathComponent("lifetime"), encoding: .utf8)
        precondition(log == "open\nclose\nopen\nclose\n", "unexpected synthetic session order: \(log)")
        print("Native helper, \(usingSDK ? "SDK" : "UiTest"), privacy, first frame, reconnect and EOF cleanup passed")
    }
}
