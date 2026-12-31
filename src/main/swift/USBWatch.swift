#if !BACKEND
import AppKit
#endif
import Foundation
import IOKit

enum USBFileMode {
    case unknown, fileTransfer, other
    case mtpOnly, missingDebug, inspectionFailed

    var withoutDebug: Bool { self == .mtpOnly || self == .missingDebug }

    // A USB product called "HDC Device" may expose MTP alone. Its name
    // identifies a cable connection, never permission to run device commands.
    static func withoutHDC(product: String?, mode: Self) -> Self {
        if mode == .fileTransfer { return .mtpOnly }
        return product == "HDC Device" ? .missingDebug : .unknown
    }

    // MTP and PTP can advertise the same USB class. Read the interface names
    // on the HDC device, independently of which app currently owns the pipes.
    static func identify(_ interfaces: [String]) -> Self {
        let names = Set(interfaces.map { $0.uppercased() })
        if !names.isDisjoint(with: ["MTP", "MTP INTERFACE"]) { return .fileTransfer }
        if !names.isDisjoint(with: ["PTP", "PTP INTERFACE"]) { return .other }
        if !names.isEmpty && names.isSubset(of: ["HDC", "HDC INTERFACE"]) { return .other }
        return .unknown
    }
}

/// A read-only physical HDC snapshot shared by the desktop watcher and Foundation backend.
/// An empty set means no matching phone; nil means IOKit could not provide a reliable snapshot.
enum BackendUSB {
    private static func value(_ entry: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func hasHDCInterface(_ device: io_service_t) -> Bool? {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var found = false
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
            if (value(child, "bInterfaceClass") as? NSNumber)?.intValue == 255,
               (value(child, "bInterfaceSubClass") as? NSNumber)?.intValue == 80,
               (value(child, "bInterfaceProtocol") as? NSNumber)?.intValue == 1 {
                found = true
            }
        }
        return IOIteratorIsValid(iterator) != 0 ? found : nil
    }

    private static func fileMode(of device: io_service_t) -> USBFileMode {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &iterator) == KERN_SUCCESS else { return .unknown }
        defer { IOObjectRelease(iterator) }
        var names: [String] = []
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
            var name = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(child, &name) == KERN_SUCCESS else { return .unknown }
            let end = name.firstIndex(of: 0) ?? name.endIndex
            names.append(String(decoding: name[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return IOIteratorIsValid(iterator) != 0 ? .identify(names) : .unknown
    }

    static func physicalSessions() -> Set<UInt64>? { snapshot()?.sessions }

    static func linkStatus(authorized: Int) -> String {
        if authorized > 0 { return "connected" }
        guard let current = snapshot(readMode: true) else { return "unknown" }
        if !current.sessions.isEmpty { return "debug-pending" }
        if current.mode == .mtpOnly { return "mtp-only" }
        if current.mode == .missingDebug { return "debug-unavailable" }
        return "disconnected"
    }

    static func snapshot(readMode: Bool = false) -> (sessions: Set<UInt64>, mode: USBFileMode)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                    IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: Set<UInt64> = []
        var mode = USBFileMode.unknown
        var cable = USBFileMode.unknown
        while case let item = IOIteratorNext(iterator), item != 0 {
            defer { IOObjectRelease(item) }
            guard (value(item, "idVendor") as? NSNumber)?.intValue == 4817 else { continue }
            guard let hdc = hasHDCInterface(item) else { return nil }
            guard hdc else {
                if readMode {
                    let product = value(item, "USB Product Name") as? String
                    let observed = USBFileMode.withoutHDC(product: product, mode: fileMode(of: item))
                    if observed.withoutDebug && cable != .mtpOnly { cable = observed }
                }
                continue
            }
            if readMode { mode = fileMode(of: item) }
            if let session = value(item, "sessionID") as? NSNumber {
                result.insert(session.uint64Value)
            } else {
                var registryID: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(item, &registryID) == KERN_SUCCESS else { return nil }
                result.insert(registryID)
            }
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
        // The authorized session set stays HDC-only. An MTP-only device can
        // change the guide but cannot start capture, import or file access.
        return (result, result.isEmpty ? cable : (result.count == 1 ? mode : .unknown))
    }
}

// The desktop and background worker share this event source. It retains only current
// IOKit session numbers, never a USB serial, device content, or a prior connection.
#if !BACKEND
@MainActor
final class USBEvents {
    private var notificationPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private(set) var sessions: Set<UInt64> = []
    private(set) var fileMode: USBFileMode = .unknown
    var fileModeChanged: ((USBFileMode) -> Void)?
    private var change: ((Int) -> Void)?
    private var armed = false

    init() {}

    deinit {
        if let notificationPort { IONotificationPortDestroy(notificationPort) }
        for iterator in iterators { IOObjectRelease(iterator) }
    }

    private func refresh(force: Bool = false) {
        guard let current = BackendUSB.snapshot(readMode: fileModeChanged != nil) else {
            // A failed registry read is not a physical detach.
            fileMode = .inspectionFailed
            fileModeChanged?(fileMode)
            return
        }
        // An interface can appear after the device. Updating the guide alone
        // must never restart the desktop backend or interrupt mirroring.
        if force || current.mode != fileMode {
            fileMode = current.mode
            fileModeChanged?(fileMode)
        }
        guard force || current.sessions != sessions else { return }
        sessions = current.sessions
        change?(sessions.count)
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let item = IOIteratorNext(iterator), item != 0 { IOObjectRelease(item) }
        if armed { refresh() }
    }

    // Deliver the initial snapshot after arming all notifications.
    func start(_ change: @escaping (Int) -> Void) -> Bool {
        self.change = change
        guard let port = IONotificationPortCreate(kIOMainPortDefault),
              let source = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() else { return false }
        notificationPort = port
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<USBEvents>.fromOpaque(context).takeUnretainedValue().drain(iterator)
            }
        }
        // The HDC interface can arrive after its parent device. Watch both even
        // in the login helper, which does not request file mode updates.
        let services = ["IOUSBHostDevice", "IOUSBHostInterface"]
        for service in services {
            for notification in [kIOMatchedNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                guard IOServiceAddMatchingNotification(port, notification,
                        IOServiceMatching(service), callback, context, &iterator) == KERN_SUCCESS else {
                    return false
                }
                iterators.append(iterator)
                drain(iterator)
            }
        }
        armed = true
        refresh(force: true)
        return true
    }

    func rescan() { refresh(force: true) }

    static func probe() -> Int { BackendUSB.physicalSessions()?.count ?? 0 }
}

#if !DESKTOP
// A user-scoped watcher for the USB HDC interface.
@MainActor
private final class USBWatch {
    private let app: URL
    private let hdc: URL
    private let events = USBEvents()
    private var offered: Set<UInt64> = []
    private var checking = false
    private var retry: Timer?
    private var retryDelay: TimeInterval = 1

    init(app: URL, hdc: URL) { self.app = app; self.hdc = hdc }

    nonisolated private static func run(_ url: URL, _ arguments: [String], timeout: TimeInterval = 8) -> String? {
        let task = Process()
        task.executableURL = url
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        do { try task.run() } catch { return nil }
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { task.waitUntilExit(); finished.signal() }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            task.terminate()
            return nil
        }
        guard task.terminationStatus == 0 else { return nil }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }

    nonisolated private static func authorizedPhoneCount(_ hdc: URL) -> Int {
        guard let raw = Self.run(hdc, ["list", "targets", "-v"]) else { return 0 }
        var count = 0
        for row in raw.split(separator: "\n") {
            let fields = row.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard fields.count >= 3, fields[1] == "USB", fields[2] == "Connected" else { continue }
            let id = String(fields[0])
            guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._:-".contains($0)) }) else { continue }
            let query = "param get const.product.brand; param get const.product.devicetype"
            let identity = Self.run(hdc, ["-t", id, "shell", query])?.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
            if identity.count == 2 {
                if identity[0].uppercased() == "HUAWEI" && identity[1].lowercased() == "phone" { count += 1 }
            } else {
                let brand = Self.run(hdc, ["-t", id, "shell", "param get const.product.brand"])
                let kind = Self.run(hdc, ["-t", id, "shell", "param get const.product.devicetype"])
                if brand?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "HUAWEI",
                   kind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "phone" { count += 1 }
            }
        }
        return count
    }

    private func running() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.taylorchyi.puralink")
            .contains { $0.bundleURL?.standardizedFileURL == app.standardizedFileURL }
    }

    // The installer restarts launchd before opening the workspace quietly.
    // Wait for that launch instead of sending a second, activating reopen event.
    private func updating() -> Bool {
        let fd = open(hdc.deletingLastPathComponent().path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private func offer() {
        guard !checking, !events.sessions.isEmpty else { return }
        let candidates = events.sessions.subtracting(offered)
        guard !candidates.isEmpty else { return }
        if updating() { scheduleRetry(); return }
        checking = true
        let hdc = self.hdc
        DispatchQueue.global(qos: .utility).async { [self] in
            let authorized = Self.authorizedPhoneCount(hdc) == 1
            DispatchQueue.main.async { [self] in
                checking = false
                let eligible = candidates.intersection(events.sessions)
                if authorized && events.sessions.count == 1 && !eligible.isEmpty {
                    offered.formUnion(eligible)
                    retry?.invalidate(); retry = nil
                    retryDelay = 1
                    if !running() {
                        if Self.run(URL(fileURLWithPath: "/usr/bin/open"),
                                    ["-g", "-j", app.path, "--args", "--background-connect"], timeout: 5) == nil {
                            offered.subtract(eligible)
                            scheduleRetry()
                        }
                    }
                } else if !events.sessions.subtracting(offered).isEmpty {
                    scheduleRetry()
                }
            }
        }
    }

    private func scheduleRetry() {
        guard retry == nil, !events.sessions.subtracting(offered).isEmpty else { return }
        retry = Timer.scheduledTimer(withTimeInterval: retryDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.retry = nil
                self?.offer()
            }
        }
        retryDelay = min(retryDelay * 2, 30)
    }

    func start() -> Int32 {
        guard FileManager.default.fileExists(atPath: app.path),
              FileManager.default.isExecutableFile(atPath: hdc.path) else { return 2 }
        guard events.start({ [self] _ in
            offered.formIntersection(events.sessions)
            retryDelay = 1
            retry?.invalidate(); retry = nil
            offer()
        }) else { return 3 }
        RunLoop.current.run()
        return 0
    }

    func probe() -> Int {
        guard USBEvents.probe() > 0 else { return 0 }
        return Self.authorizedPhoneCount(hdc)
    }
}

@main
private enum Main {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 || (args.count == 4 && args[1] == "--probe") else {
            fputs("usage: USBWatch [--probe] app hdc\n", stderr)
            exit(2)
        }
        let offset = args.count == 4 ? 1 : 0
        let watch = USBWatch(app: URL(fileURLWithPath: args[offset + 1]),
                             hdc: URL(fileURLWithPath: args[offset + 2]))
        if offset == 1 { print(watch.probe()); return }
        exit(watch.start())
    }
}
#endif
#endif
