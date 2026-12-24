import AppKit
import Foundation
import IOKit

// The desktop and background worker share this event source. It retains only current
// IOKit session numbers, never a USB serial, device content, or a prior connection.
@MainActor
final class USBEvents {
    private var notificationPort: IONotificationPortRef?
    private var matched: io_iterator_t = 0
    private var terminated: io_iterator_t = 0
    private(set) var sessions: Set<UInt64> = []
    private var change: ((Int) -> Void)?
    private var armed = false

    init() {}

    private static func value(_ entry: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func snapshot() -> Set<UInt64> {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                    IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: Set<UInt64> = []
        while case let item = IOIteratorNext(iterator), item != 0 {
            defer { IOObjectRelease(item) }
            guard (value(item, "idVendor") as? NSNumber)?.intValue == 4817 else { continue }
            var name = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(item, &name) == KERN_SUCCESS,
                  String(cString: name).contains("HDC Device") else { continue }
            if let session = value(item, "sessionID") as? NSNumber {
                result.insert(session.uint64Value)
            } else {
                var registryID: UInt64 = 0
                if IORegistryEntryGetRegistryEntryID(item, &registryID) == KERN_SUCCESS {
                    result.insert(registryID)
                }
            }
        }
        return result
    }

    private func refresh(force: Bool = false) {
        let current = Self.snapshot()
        guard force || current != sessions else { return }
        sessions = current
        change?(current.count)
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let item = IOIteratorNext(iterator), item != 0 { IOObjectRelease(item) }
        if armed { refresh() }
    }

    // The initial callback is delivered only after both notifications are armed.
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
        guard IOServiceAddMatchingNotification(port, kIOMatchedNotification,
                    IOServiceMatching("IOUSBHostDevice"), callback, context, &matched) == KERN_SUCCESS else { return false }
        drain(matched)
        guard IOServiceAddMatchingNotification(port, kIOTerminatedNotification,
                    IOServiceMatching("IOUSBHostDevice"), callback, context, &terminated) == KERN_SUCCESS else { return false }
        drain(terminated)
        armed = true
        refresh(force: true)
        return true
    }

    static func probe() -> Int { snapshot().count }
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

    private func offer() {
        guard !checking, !events.sessions.isEmpty else { return }
        let candidates = events.sessions.subtracting(offered)
        guard !candidates.isEmpty else { return }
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
                        if Self.run(URL(fileURLWithPath: "/usr/bin/open"), ["-g", app.path], timeout: 5) == nil {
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
