import Foundation
import CryptoKit

/// All mutable attachment state is confined to one queue. USB discovery,
/// transfers, the photo importer and the mirror each have independent lifetimes.
final class BackendWorkspace: @unchecked Sendable {
    struct Paths: Sendable {
        let app, hdc, mirror, photos, ipc: URL

        init(app: URL, ipc: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".puralink/ipc", isDirectory: true)) {
            self.app = app
            self.ipc = ipc
            let contents = app.appendingPathComponent("Contents")
            hdc = contents.appendingPathComponent("Resources/hdc/mac-arm64/hdc")
            mirror = contents.appendingPathComponent("Helpers/ScreenMoor Mirror.app/Contents/MacOS/ScreenMoorMirror")
            photos = contents.appendingPathComponent("Helpers/PuraPhotos")
        }
    }

    struct Attachment {
        var targets: [String] = []
        private var physical: Set<UInt64>?
        private var started = false
        private var missed = false

        mutating func update(_ incoming: [String], sessions: Set<UInt64>?) -> Bool {
            let replaced = sessions != nil && physical != sessions
            if let sessions { physical = sessions }
            var next = incoming
            if sessions?.isEmpty == true { next = [] }
            if next.isEmpty && !targets.isEmpty && sessions?.isEmpty == false && !replaced && !missed {
                missed = true
                return false
            }
            missed = false
            guard !started || replaced || next != targets else { return false }
            started = true
            targets = next
            return true
        }
    }

    typealias Import = @Sendable (BackendDevice, String, URL, Bool, @Sendable (String) -> Void,
                                 @Sendable ([BackendAsset]) -> Void) throws -> String
    private let paths: Paths
    private let nativeUSB: Bool
    private let socket: BackendSocket
    private let writer: BackendWriter
    private let state = DispatchQueue(label: "screenmoor.state")
    private let work = DispatchGroup()
    private let usb = DispatchQueue(label: "screenmoor.discovery", qos: .utility)
    private let imports = DispatchQueue(label: "screenmoor.photos", qos: .utility)
    private let importer: Import
    private let detection: BackendDevice
    private let jobs: BackendJobs
    private var timer: DispatchSourceTimer?
    private var scanning = false
    private var closing = false
    private var attachment = Attachment()
    private var session: Int64 = 0
    private var phone: BackendDevice.Identity?
    private var deviceKey: String?
    private var transferCheck = DispatchTime.now()
    private var serial: String? { attachment.targets.count == 1 ? attachment.targets.first : nil }
    private var supported: Bool { phone?.supported == true }

    private var sync: BackendDevice?
    private var nextImport: DispatchTime?
    private var photos = "等待连接华为手机"
    private var checked = ""
    private var times: [String: String] = [:]
    private var mirror: BackendMirror?
    private var mirrorState = "idle"
    private var protection: String?
    private var pendingStart = false
    private var retries = 0
    private var decoded: Int64 = 0
    private var dropped: Int64 = 0
    private var decoder = "pending"
    private var dark = ProcessInfo.processInfo.environment["SCREENMOOR_THEME"] == "dark"
    private var english = ProcessInfo.processInfo.environment["SCREENMOOR_LANGUAGE"] == "en"

    init(paths: Paths, nativeUSB: Bool, output: FileHandle = .standardOutput,
         importer: @escaping Import = BackendWorkspace.importPhotos) {
        self.paths = paths
        self.nativeUSB = nativeUSB
        self.importer = importer
        socket = BackendSocket(directory: paths.ipc)
        detection = BackendDevice(hdc: paths.hdc)
        writer = BackendWriter(output)
        let receipts = paths.ipc.deletingLastPathComponent().appendingPathComponent("photos/imported.sha256")
        jobs = BackendJobs(state: state, writer: writer, hdc: paths.hdc, receipts: receipts, group: work)
    }

    /// The owning process closes stdin on exit or physical detachment.
    func run(input: FileHandle = .standardInput) {
        do {
            try socket.start { [weak self] action in
                guard let self else { return "closed" }
                return self.state.sync { self.control(action) }
            }
        } catch {
            if (error as? POSIXError)?.code == .EWOULDBLOCK {
                _ = try? BackendSocket.request("show", directory: paths.ipc)
            }
            return
        }
        state.sync {
            let source = DispatchSource.makeTimerSource(queue: state)
            source.setEventHandler { [weak self] in self?.tick() }
            source.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(200))
            timer = source
            source.resume()
        }
        let decoder = JSONDecoder()
        do {
            try BackendChannel.lines(input, limit: 32 * 1024 * 1024) { line in
                let request = try decoder.decode(BackendRequest.self, from: line)
                state.sync { command(request, bytes: line.count) }
            }
        } catch { /* End this connection on a truncated or invalid parent stream. */ }
        state.sync {
            closing = true
            timer?.cancel()
            timer = nil
            detection.cancel()
            tearDown()
        }
        writer.stop()
        _ = work.wait(timeout: .now() + 18)
        socket.stop()
    }

    private func tearDown() {
        cancelImport()
        jobs.invalidate()
        BackendMTP.shared.detach()
        pendingStart = false
        stopMirror()
        times.removeAll()
    }

    private func publish() {
        guard !closing else { return }
        var event: [String: Any] = [
            "session": session, "model": phone?.name ?? "", "online": phone != nil,
            "supported": supported, "multiple": attachment.targets.count > 1, "waiting": pendingStart,
            "mirror": mirrorState, "photos": photos, "syncing": sync != nil, "checked": checked
        ]
        if let phone {
            event["details"] = ["brand": phone.brand, "modelNumber": phone.model,
                                "system": "HarmonyOS", "osVersion": phone.version]
        }
        event["deviceKey"] = deviceKey
        event["mirrorBlock"] = protection
        writer.event(event)
    }

    private func tick() {
        guard !closing else { return }
        if supported, let due = nextImport, due <= .now() { startImport("timer") }
        if pendingStart && mirror == nil && supported && !jobs.transferring { startMirror(automatic: true) }
        guard !scanning, !nativeUSB || !supported || .now() >= transferCheck else { return }
        scanning = true
        let previous = attachment
        let identified = supported
        work.enter()
        usb.async { [self] in
            defer { work.leave() }
            do {
                let targets = try detection.usbTargets()
                var update = previous
                let changed = update.update(targets, sessions: nativeUSB ? nil : BackendUSB.physicalSessions())
                let only = update.targets.count == 1 ? update.targets.first : nil
                let identity = try (changed || !identified) ? only.map { try detection.identity(serial: $0) } : nil
                state.sync {
                    scanning = false
                    guard !closing else { return }
                    transferCheck = .now() + 12
                    attachment = update
                    if changed || identity?.supported == true { attach(identity) }
                }
            } catch {
                state.sync {
                    scanning = false
                    guard !closing else { return }
                    if phone != nil {
                        attachment = Attachment()
                        attach(nil)
                    } else if .now() >= transferCheck {
                        writer.event(["notice": "未能识别 USB 设备，正在重试"])
                    }
                    transferCheck = .now() + 12
                }
            }
        }
    }

    private func attach(_ identity: BackendDevice.Identity?) {
        tearDown()
        session += 1
        phone = identity
        deviceKey = nil
        if let serial, supported {
            deviceKey = SHA256.hash(data: Data(("ScreenMoor/" + serial).utf8)).map { String(format: "%02x", $0) }.joined()
        }
        checked = ""
        if phone != nil { times["connectedAt"] = Self.timestamp() }
        retries = 0
        pendingStart = supported
        photos = phone == nil ? "等待连接华为手机" : supported ? "准备同步" : "仅华为手机支持自动同步"
        publish()
        if supported {
            startImport("connection")
            if mirror == nil { startMirror(automatic: true) }
        }
    }

    private static func timestamp() -> String {
        Date().ISO8601Format(.iso8601(timeZone: TimeZone(secondsFromGMT: 0)!, includingFractionalSeconds: true))
    }

    private func command(_ q: BackendRequest, bytes: Int) {
        guard !closing else { return }
        switch q.op {
        case "language-en", "language-zh":
            english = q.op == "language-en"
            mirror?.send(["op": "language", "english": english])
            return
        case "theme-light", "theme-dark":
            dark = q.op == "theme-dark"
            mirror?.send(["op": "theme", "dark": dark])
            return
        default: break
        }
        guard q.session == session, phone != nil, let serial,
              supported || !BackendMetrics.isQuery(q.op) else {
            jobs.fail(q.id, "连接已改变，请刷新后重试")
            return
        }
        switch q.op {
        case "discard-gallery-index": jobs.discard()
        case "cancel-transfer": jobs.cancel(q.id)
        case "resolve-conflict":
            if let name = q.targetName {
                mirror?.send(["op": "conflict", "token": q.id, "name": name, "multiple": q.destination == "multiple"])
            }
        case "clear-conflict": mirror?.send(["op": "clear", "token": q.id])
        case "mirror-feedback":
            if let text = q.destination { mirror?.send(["op": "feedback", "text": text]) }
        case "start", "stop": _ = control(q.op)
        case "sync-if-idle": startImport("manual")
        case "sync", "pause-sync":
            if sync != nil {
                cancelImport()
                photos = "本次已暂停，重新连接时自动同步"
                publish()
            } else if q.op == "sync" { startImport("manual") }
        default: jobs.submit(q, bytes: bytes, serial: serial)
        }
    }

    private func control(_ action: String) -> String {
        if closing { return "closing" }
        switch action {
        case "activity":
            var report: [String: Any] = times
            report["decodedFrames"] = mirror == nil ? 0 : decoded
            if mirror != nil {
                report["mirrorEngine"] = "appkit"
                report["videoBackend"] = decoder
                report["droppedFrames"] = dropped
            }
            guard let data = try? JSONSerialization.data(withJSONObject: report) else { return "{}" }
            return String(decoding: data, as: UTF8.self)
        case "sync": return photos
        case "show": writer.event(["show": true])
        case "start":
            guard phone != nil else { return "no_device" }
            if jobs.transferring || mirror?.stopping == true { return "busy" }
            startMirror(automatic: false)
        case "stop":
            pendingStart = false
            stopMirror()
            publish()
        default: break
        }
        return mirrorState
    }

    private func startMirror(automatic: Bool) {
        guard let serial else { return }
        if let mirror {
            if !automatic { mirror.send(["op": "focus"]) }
            return
        }
        let child = BackendMirror(automatic: automatic)
        let id = child.id
        let epoch = session
        mirror = child
        pendingStart = false
        protection = nil
        decoded = 0
        dropped = 0
        decoder = "pending"
        mirrorState = "connecting"
        times["mirrorTrigger"] = automatic ? "connection" : "manual"
        times.removeValue(forKey: "firstFrameAt")
        publish()
        work.enter()
        do {
            try child.start(binary: paths.mirror, hdc: paths.hdc, serial: serial, dark: dark, english: english,
                onEvent: { [self] event in
                    state.sync {
                        guard !closing, mirror?.id == id, mirror?.stopping == false, session == epoch else { return }
                        receive(event)
                    }
                }, ended: { [self] clean in
                    state.sync { mirrorEnded(id, clean: clean) }
                    work.leave()
                })
        } catch {
            mirrorEnded(id, clean: false)
            work.leave()
        }
    }

    private func receive(_ event: BackendMirror.Event) {
        switch event {
        case .state(let value):
            protection = ["unknown", "protected", "locked"].contains(value) ? value.uppercased() : nil
            pendingStart = protection != nil && decoded == 0 && mirror?.automatic == true
            if value == "streaming", times["firstFrameAt"] == nil { times["firstFrameAt"] = Self.timestamp() }
            mirrorState = value == "unknown" ? "connecting" : value
            publish()
        case .stats(let count, let lost, let backend):
            decoded = count
            dropped = lost
            decoder = backend
        case .drop(let paths, let gallery):
            writer.event(["droppedPaths": paths, "galleryDrop": gallery, "dropSession": session])
        case .choice(let token, let choice, let all):
            writer.event(["conflictToken": token, "choice": choice, "applyAll": all])
        }
    }

    private func stopMirror() {
        protection = nil
        decoded = 0
        mirrorState = mirror == nil ? "idle" : "stopping"
        mirror?.stop()
    }

    private func mirrorEnded(_ id: UUID, clean: Bool) {
        guard let child = mirror, child.id == id else { return }
        mirror = nil
        guard !closing else { return }
        let failure = !clean && !child.stopping
        if !child.stopping {
            pendingStart = failure && child.automatic && decoded == 0 && retries == 0
            if pendingStart { retries += 1 }
        }
        protection = nil
        mirrorState = failure ? "failed" : "idle"
        publish()
    }

    private static func importPhotos(_ device: BackendDevice, _ serial: String, _ helper: URL, _ manual: Bool,
                                     _ progress: @Sendable (String) -> Void,
                                     _ indexed: @Sendable ([BackendAsset]) -> Void) throws -> String {
        let gallery = BackendGallery(device: device, serial: serial)
        return try BackendPhotos(gallery: gallery, serial: serial, helper: helper)
            .sync(manual: manual, active: { !device.cancelled }, progress: progress, indexed: indexed)
    }

    private func cancelImport() {
        sync?.cancel()
        sync = nil
        jobs.discard()
        nextImport = nil
    }

    private func startImport(_ trigger: String) {
        guard !closing, supported, sync == nil, let serial else { return }
        let device = BackendDevice(hdc: paths.hdc)
        sync = device
        nextImport = nil
        times["syncTrigger"] = trigger
        times["syncStartedAt"] = Self.timestamp()
        times.removeValue(forKey: "syncFinishedAt")
        if trigger == "connection" { jobs.expectIndex() } else { jobs.discard() }
        photos = "正在检查手机图库"
        publish()
        work.enter()
        imports.async { [self] in
            defer { work.leave() }
            guard !device.cancelled else { return }
            let message: String
            do {
                message = try importer(device, serial, paths.photos, trigger == "manual", { [self] update in
                    state.sync {
                        if sync === device && photos != update { photos = update; publish() }
                    }
                }, { [self] items in
                    state.sync { if sync === device { jobs.offer(items) } }
                })
            } catch { message = "同步中断，请检查 USB 和照片权限后重试" }
            state.sync {
                guard sync === device, !closing else { return }
                sync = nil
                photos = message
                let time = Self.timestamp()
                times["syncFinishedAt"] = time
                if ["新增", "无新增", "暂无可同步"].contains(where: message.hasPrefix) {
                    if !message.contains("待重试"), trigger == "connection" { times["connectionScanFinishedAt"] = time }
                    let formatter = DateFormatter()
                    formatter.dateFormat = "HH:mm:ss"
                    checked = formatter.string(from: Date())
                }
                nextImport = .now() + 300
                publish()
            }
        }
    }
}
