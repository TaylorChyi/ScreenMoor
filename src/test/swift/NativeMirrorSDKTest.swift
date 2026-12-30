import Darwin
import Foundation

@main
struct NativeMirrorSDKTest {
    static func checkDaemon() {
        precondition(MirrorSDKStream.imageTimedOut(elapsed: 4, verifiedAfter: nil))
        precondition(MirrorSDKStream.imageTimedOut(elapsed: 3, verifiedAfter: 1))
        precondition(!MirrorSDKStream.imageTimedOut(elapsed: 5, verifiedAfter: 3.5))
        precondition(MirrorSDKStream.imageTimedOut(elapsed: 6, verifiedAfter: 3.5))
        let listener = "123 1 shell S uitest start-daemon singleness\n123456\n0: 00000002 0 10000 1 1 678 @uitest_socket\n"
        let orphan = "0: 00000001 0 0 1 3 1234 @uitest_socket\n"
        let active = "0: 00000002 0 0 1 3 1235 @uitest_socket\n"
        let report = listener + orphan + "END"
        let stale = MirrorDaemon(report)!
        precondition(stale.orphaned && stale.resetCommand()!.contains("kill -9 123 "))
        precondition(MirrorDaemon.inspect.contains("TracerPid:") && stale.resetCommand()!.contains("TracerPid:"))
        let idle = MirrorDaemon(listener + "END")!
        precondition(idle.idle && idle.resetCommand(after: idle) != nil)
        precondition(idle.resetCommand(after: stale) == nil)
        precondition(stale.resetCommand(after: idle) == nil)
        let changed = MirrorDaemon(listener.replacingOccurrences(of: "678", with: "679") + "END")!
        precondition(changed.resetCommand(after: idle) == nil)
        let running = MirrorDaemon(listener.replacingOccurrences(of: "shell S", with: "shell R") + "END")!
        precondition(running.resetCommand(after: running) == nil)
        let receipt = stale.receipt(for: "TEST")
        precondition(receipt == MirrorDaemon(listener + "END")!.receipt(for: "TEST"))
        precondition(receipt != stale.receipt(for: "OTHER"))
        for id in ["123456", "678", "123 1"] {
            let changed = report.replacingOccurrences(of: id, with: "9" + id)
            precondition(receipt != MirrorDaemon(changed)!.receipt(for: "TEST"))
        }
        for peers in ["", active, active + orphan] {
            precondition(MirrorDaemon(listener + peers + "END")!.resetCommand() == nil)
            if !peers.isEmpty { precondition(MirrorDaemon(listener + peers + "END")!.resetCommand(after: idle) == nil) }
        }
        for invalid in [listener + orphan, listener + orphan + orphan + "END",
                        report.replacingOccurrences(of: "shell", with: "root"),
                        report.replacingOccurrences(of: "shell S", with: "shell T"),
                        report.replacingOccurrences(of: "singleness", with: "singleness --extension-name another"),
                        report.replacingOccurrences(of: "1234 ", with: "678 ")] {
            precondition(MirrorDaemon(invalid) == nil)
        }
    }

    static func main() throws {
        checkDaemon()
        let metadata = "/system/bin/uitest: ELF shared object, 64-bit\n7.0.0.1\nUITEST_AGENT_LIBRARY@v0.0.0#1.2.3\n"
        precondition(NativeMirrorSDK.toolInfo(metadata)?.count == 3)
        for unexpected in ["", metadata + "trailing", metadata.replacingOccurrences(of: "7.0.0.1", with: "[Fail]"),
                           metadata.replacingOccurrences(of: "UITEST_AGENT_LIBRARY", with: "other"),
                           metadata.replacingOccurrences(of: "ELF", with: String(repeating: "A", count: 600))] {
            precondition(NativeMirrorSDK.toolInfo(unexpected) == nil)
        }
        let rules = """
        DEMO12345 tcp:3000 localabstract:uitest_socket [Forward]
        OTHER1234 tcp:3001 localabstract:uitest_socket [Forward]
        DEMO12345 tcp:3002 localabstract:other [Forward]
        DEMO12345 tcp:3003 localabstract:uitest_socket [Reverse]
        DEMO12345 tcp:3004 localabstract:uitest_socket [Forward]
        DEMO12345 tcp:3005 localabstract:scrcpy_grpc_socket [Forward]
        DEMO12345 tcp:3006 localabstract:scrcpy_grpc_socket [Forward]
        DEMO12345 tcp:3007 tcp:8012 [Forward]
        DEMO12345 tcp:3008 tcp:5000 [Forward]
        DEMO12345 tcp:3009 tcp:8012 [Forward]
        """
        precondition(NativeMirrorSDK.ownedPorts(["3000", "3001", "3002", "3003", "03004", "-1", "video-3005", "3006"],
            rules: rules, serial: "DEMO12345").map(\.0) == [3000, 3005])
        precondition(NativeMirrorSDK.ownedPorts(["uitest-3007", "grpc-3008", "grpc-3009", "3009"],
            rules: rules, serial: "DEMO12345").map(\.0) == [3007, 3008])
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("screenmoor-sdk-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let launcher = root.appendingPathComponent("launcher")
        let phone = root.appendingPathComponent("phone.py")
        let marker = root.appendingPathComponent("mode")
        let controls = root.appendingPathComponent("controls")
        let pidFile = root.appendingPathComponent("pid")
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        exec /usr/bin/python3 ./phone.py "$@"
        """.write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        try """
        import json,os,signal,struct,sys,time
        assert sys.argv[1:]==['--mirror-sdk']
        open('pid','w').write(str(os.getpid()))
        line=sys.stdin.buffer.readline()
        if not line: sys.exit(2)
        config=json.loads(line)
        with open('controls','a') as log: log.write(json.dumps(config)+'\\n')
        mode=open('mode').read().strip()
        def frame(kind,payload=b''):
            sys.stdout.buffer.write(bytes([kind])+struct.pack('>I',len(payload))+payload)
            sys.stdout.buffer.flush()
        if mode=='stall':
            signal.signal(signal.SIGTERM,signal.SIG_IGN)
            frame(2)
            time.sleep(12)
        elif mode=='eof':
            sys.stdout.buffer.write(b'\\x01\\x00\\x00')
            sys.exit(0)
        elif mode in ('signal','changed','expired'):
            directory=os.environ['SCREENMOOR_PORT_DIR']
            if config['op']=='images':
                if mode=='changed': open(directory+'/changed','w').close()
                open(directory+'/images-ready','w').close()
                # No image. Upgrade should start from the real forward signal.
            else:
                assert config['op']=='open'
                if mode=='signal':
                    assert open(directory+'/version').read().strip()=='7.0.0.1'
                else: assert not os.path.exists(directory+'/version')
                frame(1,b'video')
        elif mode in ('shared','unresponsive','no-encoder'):
            assert config['op']=='images'
            # A delayed capability record must not launch a second encoder.
            if mode=='unresponsive': time.sleep(2.65)
            frame(6)
            open(os.environ['SCREENMOOR_PORT_DIR']+'/images-ready','w').close()
            if mode!='unresponsive': frame(5,bytes([255,216,255,1,255,217]))
        elif mode=='upgrade':
            if config['op']=='images':
                frame(5,bytes([255,216,255,1,255,217]))
            else:
                assert config['op']=='open'
                frame(1,b'video')
        elif mode=='preview':
            assert config['preview']==1
            jpg=bytes([255,216,255,1,255,217])
            frame(4,b'bad')
            for _ in range(5): frame(4,jpg)
            frame(2)
            frame(1,b'video')
            frame(4,jpg)
        elif mode=='error': frame(3)
        elif mode=='empty': frame(1)
        elif mode=='oversize':
            sys.stdout.buffer.write(b'\\x01'+struct.pack('>I',8388609))
            sys.stdout.buffer.flush()
        else:
            frame(2)
            for index in range(128 if mode=='stress' else 1):
                frame(1,b'\\x00\\x00\\x00\\x01'+bytes([index%256]))
        for line in sys.stdin.buffer:
            value=json.loads(line)
            if mode=='no-encoder':
                if value['op']=='upgrade':
                    frame(10)
                    frame(5,bytes([255,216,255,2,255,217]))
                if value['op']=='home': frame(7)
            if mode=='shared':
                op=value['op']
                if op=='upgrade':
                    frame(2)
                    frame(1,b'video')
                    frame(5,bytes([255,216,255,2,255,217]))
                if op=='home': frame(7)
                if op=='back': frame(9)
            if mode=='upgrade' and value['op'] in ('down','up'):
                with open('contacts','a') as log: log.write('%s %s %d\\n'%(config['op'],value['op'],value['x']))
            with open('controls','a') as log: log.write(json.dumps(value)+'\\n')
            if value.get('op')=='close': break
        """.write(to: phone, atomically: true, encoding: .utf8)
        let hdc = root.appendingPathComponent("hdc")
        try Data([1]).write(to: hdc)
        func mode(_ value: String) throws { try value.write(to: marker, atomically: true, encoding: .utf8) }
        func ended() throws {
            let pid = try Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
            let deadline = Date().addingTimeInterval(2)
            while kill(pid, 0) == 0 && Date() < deadline { usleep(10_000) }
            precondition(kill(pid, 0) != 0 && errno == ESRCH, "SDK child must be reaped")
        }
        try mode("normal")
        let warm = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher, cancelled: { false })
        try warm.prepare()
        try warm.prepare()
        let limit = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: pidFile.path) && Date() < limit { usleep(10_000) }
        warm.stop()
        try ended()
        precondition(!FileManager.default.fileExists(atPath: controls.path), "preparation sent a device command")
        for cycle in 0..<4 {
            let ready = DispatchSemaphore(value: 0)
            let frame = DispatchSemaphore(value: 0)
            let sdk = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher, cancelled: { false })
            if cycle == 0 { try sdk.prepare() }
            try sdk.open(scale: cycle % 2 + 1, onPacket: { bytes in
                if bytes.count == 5 { frame.signal() }
            }, onReady: { ready.signal() }, onError: { _ in preconditionFailure("unexpected SDK error") })
            precondition(ready.wait(timeout: .now() + 3) == .success)
            precondition(frame.wait(timeout: .now() + 3) == .success)
            try sdk.touch(.down, x: 5, y: 6)
            try sdk.touch(.move, x: 5, y: 9)
            try sdk.touch(.up, x: 5, y: 9)
            try sdk.requestKeyframe()
            try sdk.setOrientation(.horizontal)
            sdk.stop()
            try ended()
        }
        let log = try String(contentsOf: controls, encoding: .utf8)
        precondition(log.contains("\"serial\": \"SERIAL123\""))
        precondition(log.contains("\"op\": \"down\""))
        precondition(log.contains("\"op\": \"keyframe\""))
        precondition(log.contains("\"op\": \"horizontal\""))
        precondition(log.components(separatedBy: "\"op\": \"close\"").count == 5)

        try mode("preview")
        let bridge = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher, cancelled: { false })
        let previews = AtomicCount()
        let live = DispatchSemaphore(value: 0)
        try bridge.open(scale: 1, onPreview: { data in
            precondition(data == Data([255,216,255,1,255,217]) && previews.advance() <= 3)
        }, onPacket: { data in
            precondition(data == Data("video".utf8) && previews.advance() == 4)
            live.signal()
        }, onReady: {}, onError: { _ in preconditionFailure("preview stream failed") })
        precondition(live.wait(timeout: .now() + 5) == .success)
        bridge.stop()
        try ended()

        // An encoder may still be negotiating when a user starts a drag.
        // Finish that contact on the image stream, even across HD handover.
        try mode("upgrade")
        let images = DispatchSemaphore(value: 0)
        let video = DispatchSemaphore(value: 0)
        let pair = MirrorSDKStream(prepared: nil, serial: "SERIAL123", hdc: hdc, launcher: launcher,
            cleanup: { _,_ in preconditionFailure("no forwards to remove") }, cancelled: { false })
        try pair.open(scale: 1, onImages: { _ in images.signal() }, verifyUpgrade: { encoder in
            precondition(images.wait(timeout: .now() + 3) == .success)
            precondition(encoder != nil)
            encoder?.supplyToolInfo(metadata)
            try pair.touch(.down, x: 7, y: 8)
        }, onPacket: { bytes in
            precondition(bytes == Data("video".utf8))
            video.signal()
        }, onReady: {}, onError: { _ in preconditionFailure("unexpected upgrade failure") })
        precondition(video.wait(timeout: .now() + 5) == .success)
        pair.confirmVideo()
        try pair.touch(.up, x: 7, y: 8)
        try pair.touch(.down, x: 9, y: 10)
        try pair.touch(.up, x: 9, y: 10)
        pair.stop()
        try ended()
        let contacts = try String(contentsOf: root.appendingPathComponent("contacts"), encoding: .utf8)
            .split(separator: "\n")
        precondition(contacts.filter { $0.hasPrefix("images ") } == ["images down 7", "images up 7"])
        precondition(contacts.filter { $0.hasPrefix("open ") } == ["open down 9", "open up 9"])

        try mode("shared")
        try Data().write(to: controls)
        let jpeg = AtomicCount(), avc = DispatchSemaphore(value: 0)
        let shared = MirrorSDKStream(prepared: nil, serial: "SERIAL123", hdc: hdc, launcher: launcher,
            cleanup: { _,_ in preconditionFailure() }, cancelled: { false })
        var checks = 0
        try shared.open(scale: 1, onImages: { _ in _ = jpeg.advance() }, verifyUpgrade: { encoder in
            precondition(encoder == nil)
            checks += 1
        }, onPacket: { data in
            precondition(data == Data("video".utf8))
            avc.signal()
        }, onReady: {}, onError: { _ in preconditionFailure() })
        precondition(checks == 1 && avc.wait(timeout: .now() + 3) == .success)
        let sent = try shared.navigate(.home)
        precondition(sent && jpeg.advance() == 3, "JPEG retired before a decoded HD frame")
        try shared.touch(.down, x: 1, y: 2)
        shared.confirmVideo()
        shared.confirmVideo()
        try shared.touch(.up, x: 1, y: 2)
        try shared.requestKeyframe()
        do {
            _ = try shared.navigate(.back)
            preconditionFailure("uncertain navigation result returned success")
        } catch NativeMirrorDevice.Failure.commandFailed { }
        let fallback = try shared.navigate(.home)
        precondition(!fallback)
        let until = Date().addingTimeInterval(2)
        while Date() < until, !(try String(contentsOf: controls, encoding: .utf8)).contains("retire") { usleep(10000) }
        shared.stop()
        try ended()
        let operations = try String(contentsOf: controls, encoding: .utf8).split(separator: "\n").map {
            (try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any])["op"] as! String
        }
        precondition(operations.sorted() == ["images","upgrade","home","down","up","retire","keyframe","back","close"].sorted())

        try mode("no-encoder")
        let rejected = DispatchSemaphore(value: 0), continuing = DispatchSemaphore(value: 0)
        let remainingPreviews = AtomicCount()
        let interactive = MirrorSDKStream(prepared: nil, serial: "SERIAL123", hdc: hdc, launcher: launcher,
            cleanup: { _,_ in preconditionFailure() }, cancelled: { false })
        try interactive.open(scale: 1, onImages: { _ in
            if remainingPreviews.advance() == 2 { continuing.signal() }
        }, verifyUpgrade: { _ in }, onPacket: { _ in preconditionFailure() }, onReady: {}, onError: {
            precondition($0 == .encoderUnavailable)
            rejected.signal()
        })
        precondition(rejected.wait(timeout: .now() + 2) == .success)
        precondition(continuing.wait(timeout: .now() + 2) == .success)
        let home = try interactive.navigate(.home)
        precondition(home)
        interactive.stop()
        try ended()

        try mode("unresponsive")
        try Data().write(to: controls)
        // A slow Java exit must not prevent the capture queue from reporting
        // the verified timeout. No real device or forwarding rule is involved.
        try """
        #!/bin/sh
        if [ "$1" = list ]; then echo 'SERIAL123 USB Connected'; exit 0; fi
        case "$4" in
            *'-w 17'*) echo 'WinId: 17'; echo 'isPrivacyMode: false' ;;
            *WindowManagerService*) echo 'Focus window: 17'; echo 'com.demo 1 2 17 4 5 6 7' ;;
            *) exit 1 ;;
        esac
        """.write(to: hdc, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hdc.path)
        let hung = try NativeMirrorDevice(serial: "SERIAL123", hdc: hdc,
            extensionURL: root.appendingPathComponent("absent"), sdkURL: launcher, cacheDirectory: root)
        do {
            try hung.startVideo(singleFrame: true, onPreview: { _ in preconditionFailure() },
                                onPacket: { _ in preconditionFailure() }, onReady: {}, onError: { _ in })
            preconditionFailure("unresponsive daemon received another connection")
        } catch NativeMirrorDevice.Failure.sdkStalled { }
        let beforeStop = try String(contentsOf: controls, encoding: .utf8)
        precondition(!beforeStop.contains("close") && !hung.canStartSDK)
        hung.stopVideo()
        try ended()
        let attempts = try String(contentsOf: controls, encoding: .utf8)
        precondition(attempts.contains("close") && !attempts.contains("upgrade") && !attempts.contains("\"open\""))

        for scenario in ["signal", "changed", "expired"] {
            try mode(scenario)
            let noPorts: NativeMirrorSDK.Cleanup = { _,_ in preconditionFailure("no port ownership") }
            let initial = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher,
                                          cleanup: noPorts, cancelled: { false })
            try initial.prepare()
            let now = ProcessInfo.processInfo.systemUptime
            initial.supplyToolInfo(metadata, at: scenario == "expired" ? now - 5 : now)
            let stream = MirrorSDKStream(prepared: initial, serial: "SERIAL123", hdc: hdc,
                                         launcher: launcher, cleanup: noPorts, cancelled: { false })
            let received = DispatchSemaphore(value: 0)
            var verifications = 0
            try stream.open(scale: 1, onImages: { _ in preconditionFailure() }, verifyUpgrade: { refresh in
                verifications += 1
                precondition(initial.hasImageForward && (refresh == nil) == (scenario == "signal"))
                precondition(ProcessInfo.processInfo.systemUptime - now < 2)
            }, onPacket: { _ in received.signal() }, onReady: {}, onError: { _ in preconditionFailure() })
            precondition(verifications == 1 && received.wait(timeout: .now() + 4) == .success)
            stream.stop()
            try ended()
        }

        try mode("stress")
        let stress = DispatchSemaphore(value: 0)
        let count = AtomicCount()
        let sdk = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher, cancelled: { false })
        try sdk.open(scale: 1, onPacket: { _ in
            if count.advance() == 128 { stress.signal() }
        }, onReady: {}, onError: { _ in preconditionFailure("stress stream failed") })
        precondition(stress.wait(timeout: .now() + 5) == .success)
        sdk.stop()
        try ended()

        // A bridge that stops reading must neither block input indefinitely
        // nor survive a close. Its reader must not interfere with the next open.
        try mode("stall")
        let stalled = DispatchSemaphore(value: 0)
        try sdk.open(scale: 1, onPacket: { _ in preconditionFailure() }, onReady: { stalled.signal() },
                     onError: { _ in preconditionFailure("stop should suppress late errors") })
        precondition(stalled.wait(timeout: .now() + 3) == .success)
        let start = DispatchTime.now()
        try sdk.touch(.down, x: 3, y: 8)
        do {
            for x in 0..<16_000 { try sdk.touch(.move, x: x, y: 8) }
            preconditionFailure("expected bounded pipe backpressure")
        } catch NativeMirrorDevice.Failure.videoUnavailable {}
        sdk.stop()
        precondition(DispatchTime.now() < start + 5)
        try ended()
        try mode("normal")
        let reopened = DispatchSemaphore(value: 0)
        try sdk.open(scale: 1, onPacket: { _ in reopened.signal() }, onReady: {}, onError: { _ in preconditionFailure() })
        precondition(reopened.wait(timeout: .now() + 3) == .success)
        try sdk.touch(.down, x: 19, y: 20)
        sdk.stop()
        try ended()
        let recent = try String(contentsOf: controls, encoding: .utf8).split(separator: "\n").suffix(2)
        precondition(recent.first?.contains("\"op\": \"up\"") == true)
        precondition(recent.last?.contains("\"op\": \"close\"") == true)
        for failure in ["error", "empty", "oversize", "eof"] {
            try mode(failure)
            let failed = DispatchSemaphore(value: 0)
            let sdk = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc, launcher: launcher, cancelled: { false })
            try sdk.open(scale: 1, onPacket: { _ in preconditionFailure("invalid stream emitted a frame") },
                onReady: {}, onError: { _ in failed.signal() })
            precondition(failed.wait(timeout: .now() + 3) == .success)
            sdk.stop()
            try ended()
        }
        let missing = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc,
            launcher: root.appendingPathComponent("missing"), cancelled: { false })
        do { try missing.open(scale: 1, onPacket: { _ in }, onReady: {}, onError: { _ in });
            preconditionFailure("missing launcher started") }
        catch { missing.stop() }
        let cancelled = NativeMirrorSDK(serial: "SERIAL123", hdc: hdc,
            launcher: launcher, cancelled: { true })
        do { try cancelled.open(scale: 1, onPacket: { _ in }, onReady: {}, onError: { _ in });
            preconditionFailure("cancelled launch started") }
        catch NativeMirrorDevice.Failure.cancelled { cancelled.stop() }
        print("NativeMirrorSDK synthetic process, controls, errors, stress and cleanup PASS")
    }
}

private final class AtomicCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func advance() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
}
