import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@main
struct NativeMirrorDeviceTest {
    static func checkRecovery(in dir: URL) throws {
        for route in [["-m", "-s", "127.0.0.1:8710"], ["list", "targets"],
                      ["-s", "8710", "-t", "127.0.0.1:5555"], ["-t", "localhost:5555"]] {
            precondition(NativeMirrorDevice.unrelatedHDC(route))
        }
        for route in [[], ["-t", "SERIAL123"], ["-t", "192.168.1.2:5555"],
                      ["-t", "127.0.0.1:5555-extra"], ["-s", "8710", "shell"],
                      ["file", "send"], ["-s"], ["-t"], ["shell"]] {
            precondition(!NativeMirrorDevice.unrelatedHDC(route))
        }
        let fm = FileManager.default
        let hdc = dir.appendingPathComponent("fake-hdc")
        let mode = dir.appendingPathComponent("scenario")
        let report = "123 1 shell S uitest start-daemon singleness\n123456\n0: 00000002 0 10000 1 1 678 @uitest_socket\n0: 00000001 0 0 1 3 1234 @uitest_socket\nEND"
        // The fake connector never evaluates the incoming command.
        try """
        #!/bin/sh
        cd "${0%/*}" || exit 1
        IFS= read -r test < scenario
        case "$1" in
          list) echo 'SERIAL123 USB Connected'; exit 0 ;;
          fport) if [ "$test" = forward ]; then echo 'busy'; else echo '[Empty]'; fi; exit 0 ;;
        esac
        case "$4" in
          *WindowManagerService*)
            printf 'Focus window: 19\\ncom.demo 1 2 19 4 5 6 7\\nSCREENMOOR_WINDOW_DETAIL\\nWinId: 19\\n'
            if [ "$test" = cover ]; then echo 'isPrivacyMode: true'; else echo 'isPrivacyMode: false'; fi ;;
          *'kill -9 '*) : > reset; echo RESET ;;
          *'@uitest_socket'*)
            if [ -f reset ]; then echo ABSENT; exit 0; fi
            if [ "$test" = changed ] && [ -e checked ]; then echo ABSENT; exit 0; fi
            : > checked
            case "$test" in
              idle*) echo '\(report)' | grep -v ' 1 3 1234 ' ;;
              invalid) echo UNKNOWN ;;
              *) echo '\(report)' ;;
            esac ;;
          *) exit 1 ;;
        esac
        """.write(to: hdc, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        let device = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: dir,
                                            sdkURL: dir, cacheDirectory: dir)
        let receipt = dir.appendingPathComponent("ScreenMoor-UiTest-v1")
        let ticket = device.commandTicket
        let idle = MirrorDaemon(report.replacingOccurrences(of: "0: 00000001 0 0 1 3 1234 @uitest_socket\n", with: ""))!
        let scenarios: [(String, NativeMirrorDevice.Recovery)] = [
            ("foreign", .unowned), ("forward", .busy), ("cover", .busy), ("busy", .busy),
            ("changed", .changed), ("cancel", .unavailable), ("invalid", .unknownDaemon),
            ("idle", .idle(idle)), ("idleBusy", .busy), ("idleAgain", .reset), ("owned", .reset)
        ]
        for (scenario, expected) in scenarios {
            try scenario.write(to: mode, atomically: true, encoding: .utf8)
            try? fm.removeItem(at: dir.appendingPathComponent("checked"))
            try? fm.removeItem(at: dir.appendingPathComponent("reset"))
            try MirrorDaemon(report)!.receipt(for: scenario == "foreign" ? "OTHER" : "SERIAL123").write(to: receipt)
            let result = device.recoverSDK(stalled: true, ticket: scenario == "cancel" ? ticket + 1 : ticket,
                previousIdle: ["idleBusy", "idleAgain"].contains(scenario) ? idle : nil,
                hostIdle: { scenario != "busy" && scenario != "idleBusy" })
            precondition(result == expected, scenario)
            precondition(fm.fileExists(atPath: dir.appendingPathComponent("reset").path) == (expected == .reset), scenario)
        }
    }

    static func main() throws {
        try testKeyChannel()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("screenmoor-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try checkRecovery(in: directory)
        let hdc = directory.appendingPathComponent("hdc")
        let capture = directory.appendingPathComponent("ScreenMoorCapture.so")
        let calls = directory.appendingPathComponent("calls")
        let slow = directory.appendingPathComponent("slow")
        let started = directory.appendingPathComponent("started")
        let hang = directory.appendingPathComponent("hang")
        let legacy = directory.appendingPathComponent("legacy")
        let ambiguous = directory.appendingPathComponent("ambiguous")
        let wrongToken = directory.appendingPathComponent("wrong-token")
        let noVideo = directory.appendingPathComponent("no-video")
        let port = directory.appendingPathComponent("port")
        let controls = directory.appendingPathComponent("controls")
        let fakePhone = directory.appendingPathComponent("fake-phone.py")
        try Data([1, 2, 3]).write(to: capture)
        let image = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        let jpeg = NSMutableData()
        let encoder = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(encoder, image, nil)
        precondition(CGImageDestinationFinalize(encoder))
        precondition((jpeg as Data).starts(with: [0xff, 0xd8]))
        try (jpeg as Data).write(to: directory.appendingPathComponent("frame.jpg"))
        try """
        import socket,struct,sys,time
        port=int(sys.argv[1]); token=sys.argv[2].encode(); output=sys.argv[3]; frame=sys.argv[4]
        if len(sys.argv)>5 and sys.argv[5]=='wrong': token=b'0'*32
        if len(token)!=32: sys.exit(5)
        sock=socket.create_connection(('127.0.0.1',port),timeout=5)
        sock.sendall(token)
        if sock.recv(1)!=b'\\x11': sys.exit(3)
        sock.sendall(b'\\x02'+struct.pack('>I',0))
        if sys.argv[5]=='no-video':
            for _ in range(36):
                sock.sendall(b'\\x04'+struct.pack('>I',0))
                time.sleep(0.25)
            sys.exit(0)
        payload=open(frame,'rb').read()
        sock.sendall(b'\\x01'+struct.pack('>I',len(payload))+payload)
        with open(output,'ab',buffering=0) as log:
            while True:
                op=sock.recv(1)
                if not op: break
                if op in (b'\\x01',b'\\x02',b'\\x03'):
                    coordinates=b''
                    while len(coordinates)<8:
                        part=sock.recv(8-len(coordinates))
                        if not part: sys.exit(4)
                        coordinates+=part
                    x,y=struct.unpack('>II',coordinates)
                    log.write((str(op[0])+' '+str(x)+' '+str(y)+'\\n').encode())
                else:
                    log.write((str(op[0])+'\\n').encode())
                    if op==b'\\x08': break
        sock.close()
        """.write(to: fakePhone, atomically: true, encoding: .utf8)
        let hdcScript = """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(calls.path)'
        if [ "$1 $2 $3" = 'list targets -v' ]; then
          printf 'SERIAL123 USB Connected\\n'
          if [ -e '\(hang.path)' ]; then exec 1>&- 2>&-; sleep 7; fi
          exit 0
        fi
        if [ "$3" = 'file' ]; then printf 'File transfer finish\\n'; exit 0; fi
        if [ "$3" = 'rport' ]; then printf '%s' "${5#tcp:}" > '\(port.path)'; printf 'Forwardport result:OK\\n'; exit 0; fi
        if [ "$3" = 'fport' ]; then printf 'Remove forward ruler success\\n'; exit 0; fi
        case "$4" in *snapshot_display*) /usr/bin/base64 -i '\(directory.appendingPathComponent("frame.jpg").path)'; exit 0 ;; esac
        case "$4" in *'rm -f /data/local/tmp/screenmoor-'*) printf 'removed\\n'; exit 0 ;; esac
        case "$4" in *'uitest start-daemon singleness'*)
          set -- $4
          while [ "$#" -gt 3 ]; do shift; done
          if [ -e '\(wrongToken.path)' ]; then fault=wrong; else fault=normal; fi
          if [ -e '\(noVideo.path)' ]; then fault=no-video; fi
          /usr/bin/python3 '\(fakePhone.path)' "$(cat '\(port.path)')" "$2" '\(controls.path)' '\(directory.appendingPathComponent("frame.jpg").path)' "$fault" >/dev/null 2>&1 &
          exit 0 ;;
        esac
        if [ -e '\(slow.path)' ] && [ "${4#*inputText}" != "$4" ]; then
          : > '\(started.path)'
          sleep 5
        fi
        if [ -e '\(directory.path)/delay-panel' ]; then
          case "$4" in *DisplayManagerService*) sleep 0.6 ;; esac
        fi
        if [ -e '\(legacy.path)' ]; then
          case "$4" in *DisplayManagerService*) exit 0 ;; *SP_daemon*) printf 'activeMode: 980x980\\n'; exit 0 ;; esac
        fi
        if [ -e '\(ambiguous.path)' ]; then
          case "$4" in *DisplayManagerService*) printf 'Bounds<L,T,W,H>: 0, 0, 980, 980,\\nBounds<L,T,W,H>: 0, 0, 1320, 2120,\\n'; exit 0 ;; *SP_daemon*) printf 'activeMode: 980x980\\n'; exit 0 ;; esac
        fi
        case "$4" in
          *DisplayManagerService*) printf 'Bounds<L,T,W,H>: 0, 0, 1272, 2860\\n' ;;
          *WindowManagerService*19*)
            if [ -e '\(directory.path)/protected' ]; then privacy=true; else privacy=false; fi
            printf 'WinId: 19\\nisPrivacyMode: %s\\n' "$privacy" ;;
          *WindowManagerService*'-a'*) printf 'Focus window: 19\\ncom.demo 1 2 19 4 5 6 7\\n' ;;
          *pasteboard_service*) printf 'MIME: text/plain\\nhello device\\n' ;;
        esac
        """
        try hdcScript.write(to: hdc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        let device = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: capture)
        try testFocusBatch(directory, capture: capture)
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
        typealias Stroke = NativeMirrorDevice.Stroke
        precondition(Stroke.character("你好") == nil && Stroke.character("中") == nil)
        precondition(Stroke.character("") == nil && Stroke.character("a;b") == nil)
        try device.type([.character("a")!, .character("B")!, .backspace, .character("c")!])
        do { try device.type(Array(repeating: .backspace, count: 5)); preconditionFailure("oversized batch") }
        catch NativeMirrorDevice.Failure.resourceLimit {}
        try device.sendKey(.copy)
        try device.sendKey(.cut)
        try device.inputText("A", x: 12, y: 20)
        try device.inputText("?", x: 12, y: 20)
        try device.inputText("7", x: 12, y: 20)
        try device.inputText("a'b\nfoo\n", x: 12, y: 20)
        try device.inputText(String(repeating: "中", count: 2001), x: 12, y: 20)
        let log = try String(contentsOf: calls, encoding: .utf8)
        precondition(log.contains("uinput -K -d 2017 -u 2017 -d 2047 -d 2018 -u 2018 -u 2047 -d 2055 -u 2055 -d 2019 -u 2019"))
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
            if data.starts(with: [0xff, 0xd8]) { packet.signal() }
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
        let wire = try String(contentsOf: controls, encoding: .utf8)
        precondition(wire.contains("1 4 5") && wire.contains("2 4 20") && wire.contains("3 4 23"))
        precondition(wire.contains("5\n") && wire.contains("6\n") && wire.contains("8\n"))
        let commands = try String(contentsOf: calls, encoding: .utf8)
        precondition(commands.contains("file send " + capture.path))
        precondition(commands.contains("rport tcp:") && commands.contains("fport rm tcp:"))
        precondition(commands.contains("500"), "encoderScale 2 should use 500 permille")
        try Data().write(to: wrongToken)
        let rejected = NativeMirrorTransport(serial: "SERIAL123", extensionURL: capture, run: { args, _ in
            let task = Process()
            task.executableURL = hdc
            task.arguments = ["-t", "SERIAL123"] + args
            let output = Pipe()
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }, cancelled: { false })
        do { try rejected.open(scale: 1); preconditionFailure("wrong token accepted") }
        catch NativeMirrorDevice.Failure.timedOut { }
        rejected.stop()
        let cleanup = try String(contentsOf: calls, encoding: .utf8)
        precondition(cleanup.components(separatedBy: "fport rm tcp:").count >= 3,
                     "failed authentication must remove its reverse port")
        try FileManager.default.removeItem(at: wrongToken)
        try Data().write(to: noVideo)
        let silent = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: capture)
        let timedOut = DispatchSemaphore(value: 0)
        try silent.startVideo(onPacket: { _ in preconditionFailure() }, onReady: {}, onError: {
            precondition($0 == .timedOut)
            timedOut.signal()
        })
        precondition(timedOut.wait(timeout: .now() + 8) == .success)
        silent.stopVideo()
        try FileManager.default.removeItem(at: noVideo)
        try silent.startVideo(singleFrame: true, onPacket: { _ in packet.signal() }, onReady: {}, onError: { _ in preconditionFailure() })
        precondition(packet.wait(timeout: .now() + 3) == .success && !silent.supportsDeviceRotation)
        silent.stopVideo()
        let beforeFallback = try String(contentsOf: calls, encoding: .utf8)
        let missing = directory.appendingPathComponent("missing-extension")
        let compatible = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: missing)
        try compatible.startVideo(singleFrame: true, onPacket: { data in
            if data.starts(with: [0xff, 0xd8, 0xff]) { packet.signal() }
        }, onReady: {}, onError: { _ in preconditionFailure() })
        precondition(packet.wait(timeout: .now() + 3) == .success)
        precondition(!compatible.supportsDeviceRotation)
        try compatible.sendTouch(op: .down, x: 10, y: 50)
        try compatible.sendTouch(op: .up, x: 10, y: 50)
        compatible.cancelCommands()
        compatible.stopVideo()
        let fallbackLog = try String(contentsOf: calls, encoding: .utf8)
        precondition(fallbackLog.contains("uinput -T -c 10 50"))
        precondition(fallbackLog.dropFirst(beforeFallback.count).components(separatedBy: "snapshot_display").count == 2)
        precondition(fallbackLog.contains("test ! -L /data/local/tmp/screenmoor-frame-"))
        try testSDKSelection(hdc: hdc, capture: capture, missing: missing)
        try testRecovery()
        print("NativeMirrorDevice synthetic HDC, TCP, snapshot fallback and interrupted capture cleanup PASS")
    }

    private static func testKeyChannel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = root.appendingPathComponent("hdc")
        let log = root.appendingPathComponent("keys")
        try """
        #!/usr/bin/env python3
        import os,sys,time
        log=os.environ.get('MIRROR_KEY_TEST_LOG')
        if os.environ.get('MIRROR_KEY_TEST_SLOW')=='1':
            open(log+'.warming','w').close()
            time.sleep(1.25)
        sys.stdout.write('$ ');sys.stdout.flush()
        line=sys.stdin.readline()
        assert line.startswith("printf 'SM%s") and 'while read -r' in line
        sys.stdout.write(line+'\\r\\n');sys.stdout.flush()
        if os.environ.get('MIRROR_KEY_TEST_HANG')=='1':
            sys.stdout.write('SMREADY\\r\\n');sys.stdout.flush()
            assert sys.stdin.readline().strip()=='1 1'
            with open(log,'a') as f:f.write('uinput -K -d 1 -u 1\\n')
            time.sleep(3)
        elif os.environ.get('MIRROR_KEY_TEST_STALE')=='1':
            sys.stdout.write('SMREADY\\r\\n');sys.stdout.flush()
            assert sys.stdin.readline().strip()=='1 1'
            sys.stdout.write('SM0:0\\r\\n');sys.stdout.flush()
        else:
            # Exercise the actual shell loop, including the exit status and command arguments.
            fake='uinput() { echo "uinput $*" >> "$MIRROR_KEY_TEST_LOG"; }; '
            os.execl('/bin/sh','sh','-c',fake+line)
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        setenv("MIRROR_KEY_TEST_LOG", log.path, 1)
        setenv("MIRROR_KEY_TEST_SLOW", "1", 1)
        let warming = MirrorKeyChannel(hdc: fake, serial: "synthetic")
        let warmingSignal = log.path + ".warming"
        DispatchQueue.global().async { warming.prepare() }
        let timeout = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: warmingSignal) && Date() < timeout { usleep(10_000) }
        precondition(FileManager.default.fileExists(atPath: warmingSignal))
        let start = DispatchTime.now()
        let warmSent = try warming.send(.home)
        precondition(!warmSent && DispatchTime.now() < start + .milliseconds(300))
        warming.stop()
        unsetenv("MIRROR_KEY_TEST_SLOW")
        let channel = MirrorKeyChannel(hdc: fake, serial: "synthetic")
        channel.prepare()
        let homeSent = try channel.send(.home)
        let backSent = try channel.send(.back)
        let copySent = try channel.send(.copy)
        precondition(homeSent && backSent && !copySent)
        let lines = try String(contentsOf: log, encoding: .utf8)
        precondition(lines == "uinput -K -d 1 -u 1\nuinput -K -d 2 -u 2\n")
        channel.stop()
        do { _ = try channel.send(.home); preconditionFailure("stopped key channel sent") }
        catch MirrorKeyChannel.Failure.cancelled {}
        let unavailable = MirrorKeyChannel(hdc: root.appendingPathComponent("missing"), serial: "synthetic")
        unavailable.prepare()
        let sentWithoutShell = try unavailable.send(.home)
        precondition(!sentWithoutShell)
        unavailable.stop()
        setenv("MIRROR_KEY_TEST_STALE", "1", 1)
        let stale = MirrorKeyChannel(hdc: fake, serial: "synthetic")
        stale.prepare()
        do { _ = try stale.send(.home); preconditionFailure("stale acknowledgement accepted") }
        catch MirrorKeyChannel.Failure.rejected {}
        stale.stop()
        unsetenv("MIRROR_KEY_TEST_STALE")
        setenv("MIRROR_KEY_TEST_HANG", "1", 1)
        defer { unsetenv("MIRROR_KEY_TEST_HANG") }
        let hanging = MirrorKeyChannel(hdc: fake, serial: "synthetic")
        hanging.prepare()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do { _ = try hanging.send(.home); preconditionFailure("hung command succeeded") }
            catch { finished.signal() }
        }
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            if (try? String(contentsOf: log, encoding: .utf8).components(separatedBy: "uinput -K -d 1").count) == 3 { break }
            usleep(10_000)
        }
        hanging.cancel()
        precondition(finished.wait(timeout: .now() + 1) == .success)
        hanging.stop()
    }

    private static func testFocusBatch(_ root: URL, capture: URL) throws {
        let shell = root.appendingPathComponent("batch-hdc")
        let fixture = root.appendingPathComponent("windows")
        let detail = root.appendingPathComponent("window")
        let counter = root.appendingPathComponent("trips")
        // Run the generated command with fixture-only windows. The first
        // query needs two trips. Rechecking a stable focus needs one.
        let script = """
        #!/bin/sh
        printf x >> '\(counter.path)'
        hidumper() {
            case "$4" in
                '-a') cat '\(fixture.path)' ;;
                '-w 17') cat '\(detail.path)' ;;
                '-w 18') printf 'WinId: 18\\nisPrivacyMode: true\\n' ;;
                *) exit 2 ;;
            esac
        }
        eval "$4"
        """
        try script.write(to: shell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        let device = try NativeMirrorDevice(serial: "SERIAL123", hdc: shell, extensionURL: capture)
        let focus = "Focus window: 17\ncom.demo 1 2 17 4 5 6 7"
        let valid = "WinId: 17\nisPrivacyMode: false"
        let examples: [(String, String, NativeMirrorDevice.PrivacyState)] = [
            (focus, valid, .ready), (focus, "WinId: 17\nisPrivacyMode: true", .protected),
            (focus, "WinId: 18\nisPrivacyMode: false", .unknown),
            (focus, valid + "\nisPrivacyMode: true", .unknown),
            (focus + "\nFocus window: 18", valid, .unknown),
            (focus.replacingOccurrences(of: "demo", with: "keyguard"), valid, .locked),
            (focus.replacingOccurrences(of: "demo", with: "wechat"), valid, .protected),
            (focus.replacingOccurrences(of: "17", with: "18"), valid, .protected)
        ]
        for (rows, flags, expected) in examples {
            try Data(rows.utf8).write(to: fixture)
            try Data(flags.utf8).write(to: detail)
            let state = try device.startupPrivacy()
            precondition(state == expected)
        }
        let trips = try Data(contentsOf: counter).count
        precondition(trips == examples.count + 2)
    }

    private static func testSDKSelection(hdc: URL, capture: URL, missing: URL) throws {
        let root = hdc.deletingLastPathComponent()
        let launcher = root.appendingPathComponent("bridge")
        let log = root.appendingPathComponent("bridge.calls")
        let blocked = root.appendingPathComponent("protected")
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        [ "$1" = "--mirror-sdk" ] || exit 1
        read -r first || exit 1
        echo "$first" >>bridge.calls
        printf '\\002\\000\\000\\000\\000\\001\\000\\000\\000\\001V'
        while read -r command; do
            echo "$command" >>bridge.calls
            case "$command" in *close*) exit 0;; esac
        done
        """.write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        let device = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: capture, sdkURL: launcher)
        let received = DispatchSemaphore(value: 0)
        func start(_ device: NativeMirrorDevice, expectSDK: Bool) throws {
            try device.startVideo(onPacket: { bytes in
                precondition(expectSDK ? bytes == Data([86]) : bytes.starts(with: [255,216]))
                received.signal()
            }, onReady: { try? device.requestKeyframe() }, onError: { _ in preconditionFailure() })
            precondition(received.wait(timeout: .now() + 3) == .success)
            precondition(device.supportsDeviceRotation && device.backendSuffix == (expectSDK ? "-SDK" : ""))
        }
        try Data().write(to: blocked)
        let privateState = try device.checkSDKStartup()
        precondition(privateState == .protected)
        do { try start(device, expectSDK: true); preconditionFailure("private capture started") }
        catch NativeMirrorDevice.Failure.videoUnavailable {}
        precondition(!FileManager.default.fileExists(atPath: log.path))
        try FileManager.default.removeItem(at: blocked)
        let initialState = try device.checkSDKStartup()
        precondition(initialState == .ready)
        try Data().write(to: blocked)
        usleep(300_000)
        do { try start(device, expectSDK: true); preconditionFailure("expired startup reused permission") }
        catch NativeMirrorDevice.Failure.videoUnavailable {}
        precondition(!FileManager.default.fileExists(atPath: log.path))
        try FileManager.default.removeItem(at: blocked)
        let nextState = try device.checkSDKStartup()
        precondition(nextState == .ready)
        device.cancelCommands()
        try Data().write(to: blocked)
        do { try start(device, expectSDK: true); preconditionFailure("cancelled startup reused permission") }
        catch NativeMirrorDevice.Failure.videoUnavailable {}
        precondition(!FileManager.default.fileExists(atPath: log.path))
        try FileManager.default.removeItem(at: blocked)
        let delayed = root.appendingPathComponent("delay-panel")
        try Data().write(to: delayed)
        let validState = try device.checkSDKStartup()
        precondition(validState == .ready && device.openingPanel() == nil)
        try start(device, expectSDK: true)
        usleep(700_000)
        precondition(device.takeOpeningDisplay() == .init(width: 1272, height: 2860))
        precondition(device.takeOpeningDisplay() == nil)
        try FileManager.default.removeItem(at: delayed)
        try device.sendTouch(op: .down, x: 4, y: 5)
        try device.sendTouch(op: .move, x: 40, y: 5)
        try device.sendTouch(op: .up, x: 40, y: 5)
        try device.setOrientation(.horizontal)
        device.stopVideo()
        let saved = try String(contentsOf: log, encoding: .utf8)
        for op in ["open", "keyframe", "down", "move", "up", "horizontal", "close"] {
            precondition(saved.contains("\"\(op)\""))
        }
        // Privacy pauses preserve the backend. Watchdog failures try the next one.
        try start(device, expectSDK: true)
        device.retireInterruptedStream()
        device.stopVideo()
        try start(device, expectSDK: false)
        device.stopVideo()
        let preferred = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: capture,
                                               sdkURL: launcher, preferExtension: true)
        try start(preferred, expectSDK: false)
        preferred.stopVideo()
        let rejected = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: missing,
                                              sdkURL: launcher, preferExtension: true)
        try start(rejected, expectSDK: true)
        rejected.stopVideo()
        let unavailable = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc, extensionURL: capture, sdkURL: missing)
        try start(unavailable, expectSDK: false)
        unavailable.stopVideo()
    }

    private static func testRecovery() throws {
        let cleanup: NativeMirrorTransport.HDC = { args, _ in
            precondition(args.first == "shell" && args.last!.hasPrefix("test ! -L "))
            return "removed"
        }
        let serial = UUID().uuidString
        let abandoned: URL
        do {
            let lease = try MirrorCaptureLease.acquire(serial: serial, localPort: 0, run: cleanup)
            abandoned = lease.file
        }
        let active = try MirrorCaptureLease.acquire(serial: serial, localPort: 0, run: cleanup)
        precondition(!FileManager.default.fileExists(atPath: abandoned.path))
        let other = try MirrorCaptureLease.acquire(serial: serial, localPort: 0, run: cleanup)
        precondition(FileManager.default.fileExists(atPath: active.file.path), "must leave live leases alone")
        active.release(using: cleanup)
        other.release(using: cleanup)
        precondition(!FileManager.default.fileExists(atPath: active.file.path))
        // Losing the rport reply leaves ownership uncertain. Remove only the
        // exact device, endpoint pair and direction after reconnecting.
        for ours in [true, false] {
            let lease = try MirrorCaptureLease.acquire(serial: serial, localPort: 51234, run: cleanup)
            let pair = lease.pair
            let removed = DispatchSemaphore(value: 0)
            do {
                try lease.forward { args, _ in
                    precondition(args == ["rport"] + pair)
                    throw NativeMirrorDevice.Failure.timedOut
                }
                preconditionFailure()
            } catch NativeMirrorDevice.Failure.timedOut {}
            lease.release { args, _ in args.first == "shell" ? "removed" : "[Fail]" }
            precondition(FileManager.default.fileExists(atPath: lease.file.path))
            lease.release { args, _ in
                if args == ["fport", "ls"] {
                    let endpoints = pair.joined(separator: " ")
                    let other = "OTHER \(endpoints) [Reverse]\n\(serial) \(endpoints) [Forward]"
                    return ours ? other + "\n\(serial) \(endpoints) [Reverse]" : other
                }
                precondition(args == ["fport", "rm"] + pair)
                removed.signal()
                return "Remove forward ruler success"
            }
            precondition((removed.wait(timeout: .now()) == .success) == ours)
            precondition(!FileManager.default.fileExists(atPath: lease.file.path))
        }
        try FileManager.default.removeItem(at: active.file.deletingLastPathComponent())
    }
}
