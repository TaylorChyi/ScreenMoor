import AVFoundation
import AppKit
import Combine
import ImageIO
import Observation

enum InterfaceLanguage: String, CaseIterable {
    case system, zh, en
    var title: String {
        switch self {
        case .system: ui("跟随系统", "System")
        case .zh: "简体中文"
        case .en: "English"
        }
    }

    static func preferred(in languages: [String]) -> Self {
        for identifier in languages {
            switch Locale.Language(identifier: identifier).languageCode?.identifier {
            case "zh": return .zh
            case "en": return .en
            default: continue
            }
        }
        return .en
    }
}

enum InterfaceTheme: String, CaseIterable {
    case system, light, dark
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    var title: String {
        switch self {
        case .system: ui("跟随系统", "System")
        case .light: ui("浅色", "Light")
        case .dark: ui("深色", "Dark")
        }
    }
    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
}

@Observable final class InterfaceSettings {
    static let shared = InterfaceSettings()
    private let defaults: UserDefaults
    private var systemLanguage = InterfaceLanguage.preferred(in: Locale.preferredLanguages)
    var effectiveLanguage: InterfaceLanguage { language == .system ? systemLanguage : language }

    func refreshLanguage(_ languages: [String]) {
        let updated = InterfaceLanguage.preferred(in: languages)
        guard updated != systemLanguage else { return }
        systemLanguage = updated
        if language == .system { onLanguage?() }
    }

    var onLanguage: (() -> Void)?
    var onTheme: ((InterfaceTheme) -> Void)?
    var language: InterfaceLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "interfaceLanguage")
            onLanguage?()
        }
    }
    var theme: InterfaceTheme {
        didSet {
            defaults.set(theme.rawValue, forKey: "interfaceTheme")
            onTheme?(theme)
        }
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        language = InterfaceLanguage(rawValue: defaults.string(forKey: "interfaceLanguage") ?? "") ?? .system
        theme = InterfaceTheme(rawValue: defaults.string(forKey: "interfaceTheme") ?? "") ?? .system
    }
}

func ui(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    InterfaceSettings.shared.effectiveLanguage == .en ? english() : chinese()
}


struct DeviceMetrics: Decodable, Equatable {
    struct Hardware: Decodable, Equatable {
        let chip: String?
        let maxKHz, width, height: Int?

        var peak: String? {
            maxKHz.map { String(format: $0 % 10_000 == 0 ? "%.2f GHz" : "%.3f GHz", Double($0) / 1_000_000) }
        }
    }

    struct Performance: Decodable, Equatable {
        struct Cluster: Decodable, Equatable {
            let policy: String?
            let cpus: [Int]
            let minKHz, maxKHz: Int
            var cpuList: String {
                if let first = cpus.first, let last = cpus.last, first < last, cpus == Array(first...last) {
                    return "\(first)–\(last)"
                }
                return cpus.map(String.init).joined(separator: ", ")
            }
        }
        let clusters: [Cluster]
        let gpuMinHz, gpuMaxHz: Int?
        let board, system, version: String?

        static func mhz(_ value: Int, divisor: Int) -> String {
            (value % divisor == 0 ? String(value / divisor)
                : String(format: "%.2f", Double(value) / Double(divisor))) + " MHz"
        }
    }

    struct Diagnostics: Decodable, Equatable {
        var performance: Performance?
        var architecture, kernel: String?
        var apiVersion: Int?
        var hardware, abi: String?
        var processors: Int?
        var securityPatch, hdcVersion: String?
        var health: Int?
        var technology: String?
        var microvolts, virtualWidth, virtualHeight, physicalWidth, physicalHeight: Int?
        var swapTotalKiB, swapFreeKiB: Int?

        var batteryHealth: String? {
            switch health {
            case 1: ui("正常", "Normal")
            case 2: ui("过热", "Overheating")
            case 3: ui("电压过高", "Overvoltage")
            case 4: ui("温度过低", "Too cold")
            case 5: ui("失效", "Failed")
            default: nil
            }
        }
    }

    var batteryPercent, chargingStatus, temperatureTenths: Int?
    var storageTotalKiB, storageUsedKiB, storageFreeKiB: Int?
    var memoryTotalKiB, memoryAvailableKiB: Int?
    var width, height, refreshRate: Int?
    var foldStatus, systemVersion: String?
    var uptimeMinutes: Int?
    var hardware: Hardware?
    var diagnostics: Diagnostics?

    var uptime: String? {
        guard let minutes = uptimeMinutes else { return nil }
        let days = minutes / 1440
        let hours = (minutes / 60) % 24
        return (days > 0 ? ui("\(days) 天 ", "\(days) d ") : "") + (hours > 0 ? ui("\(hours) 小时 ", "\(hours) h ") : "") + ui("\(minutes % 60) 分钟", "\(minutes % 60) min")
    }

    var batteryDetail: String {
        let state: String? = switch chargingStatus {
        case 0, 2: ui("未充电", "Not charging")
        case 1: ui("充电中", "Charging")
        case 3: ui("已充满", "Fully charged")
        default: nil
        }
        let temperature = temperatureTenths.map { String(format: "%.1f °C", Double($0) / 10) }
        return [state, temperature].compactMap { $0 }.joined(separator: " · ")
    }

    var foldDescription: String? {
        switch foldStatus {
        case "EXPAND": ui("已展开", "Unfolded")
        case "FOLD": ui("已折叠", "Folded")
        case "HALF_FOLD": ui("半折叠", "Half-folded")
        case "EXPAND_BOTH": ui("双轴已展开", "Both hinges open")
        case "HALF_BOTH": ui("双轴半折叠", "Both hinges half-folded")
        case "FOLD_EXPAND": ui("左展开，右折叠", "Left open, right folded")
        case "HALF_EXPAND": ui("左展开，右半折", "Left open, right half-folded")
        case "EXPAND_HALF": ui("左半折，右展开", "Left half-folded, right open")
        case "FOLD_HALF": ui("左半折，右折叠", "Left half-folded, right folded")
        default: nil
        }
    }

    // Only a folded snapshot from this USB session identifies the folded resolution.
    // SmartPerf may report a fixed hardware mode even while a different panel is active.
    var foldedResolution: String? {
        guard foldStatus == "FOLD", let width, let height else { return nil }
        return "\(min(width, height)) × \(max(width, height))"
    }

    var hasDisplay: Bool { (width != nil && height != nil) || refreshRate != nil || foldDescription != nil }
    var hasResources: Bool { batteryPercent != nil || storageUsedKiB != nil || memoryAvailableKiB != nil }

    static func capacity(_ kib: Int) -> String {
        let bytes = Double(kib) * 1024
        return bytes >= 1_000_000_000 ? String(format: "%.1f GB", bytes / 1_000_000_000)
            : String(format: "%.0f MB", bytes / 1_000_000)
    }
}

struct PhoneStatus: Codable, Equatable {
    struct Details: Codable, Equatable {
        let brand, modelNumber, system, osVersion: String
    }

    var session = 0
    var deviceKey: String?
    var model = ""
    var online = false
    var supported = false
    var multiple = false
    var waiting = false
    var mirrorBlock: String?
    var mirror = "idle"
    var photos = "连接手机后，自动导入新照片和视频"
    var syncing = false
    var checked = ""
    var details: Details?

    var name: String { online ? (model.isEmpty ? "HarmonyOS" : model) : ui("连接华为手机", "Connect a Huawei phone") }
    var inSession: Bool { mirror != "idle" && mirror != "stopping" }
    var canProject: Bool { online && mirror != "stopping" }
    var galleryRefreshHint: String {
        guard supported else { return ui("刷新", "Refresh") }
        return ui("刷新手机图库", "Refresh phone gallery")
    }
    var galleryImportHint: String {
        let title = ui("同步新增照片和视频到 Apple 照片", "Sync new photos and videos to Apple Photos")
        return [title, photos, checked.isEmpty ? "" : ui("上次检查  \(checked)", "Last checked  \(checked)")]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
    var syncTitle: String {
        if syncing { return ui("暂停同步", "Pause Sync") }
        if photos.contains("已暂停") { return ui("继续同步", "Resume Sync") }
        return ui("同步到照片", "Sync to Photos")
    }
    // PhotoSync reports both a scan index and the actual number of additions.
    // The scan index and the existing album size must never trigger the animation.
    var newPhotoCount: Int {
        guard photos.hasPrefix("新增 ") || photos.hasPrefix("正在同步到 Apple 照片"),
              let label = photos.range(of: "新增 ") else { return 0 }
        return Int(photos[label.upperBound...].prefix(while: \.isNumber)) ?? 0
    }

    var syncSummary: String {
        if photos.hasPrefix("请配置") { return ui("请检查系统照片图库路径或外置硬盘", "Check the system photo library path or external drive") }
        if photos.hasPrefix("请在系统设置") { return ui("请在系统设置中允许完全访问照片", "Allow full Photos access in System Settings") }
        if photos.hasPrefix("按 ⌘") || photos.hasPrefix("按 ⇧⌘") { return ui("点「同步到照片」授权访问 Apple 照片", "Click Sync to Photos to authorise Apple Photos access") }
        if photos.hasPrefix("照片图库路径") { return ui(photos, "Paused. Check the system photo library path or external drive.") }
        if photos.hasPrefix("存储空间不足") { return ui(photos, "Paused. Free up storage on your Mac to continue.") }
        if photos.contains("已暂停") { return ui("本次已暂停，重连后自动同步", "Paused until you resume or reconnect") }
        if photos.hasPrefix("同步中断") { return ui("请检查 USB 和照片权限后重试", "Check USB and Photos access, then retry") }
        if photos.hasPrefix("准备同步") || photos.hasPrefix("连接手机后") { return ui("准备同步", "Preparing to sync") }
        if photos.hasPrefix("暂无可同步") { return ui("暂无可同步的本地照片或视频", "No local photos or videos to sync") }
        if photos.hasPrefix("无新增") { return ui(photos, "No new items") }
        if photos.hasPrefix("新增") {
            let counts = photos.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if counts.count >= 2 {
                let extra = photos.contains("待重试") && counts.count > 2 ? " · \(counts[2]) to retry" : ""
                return ui(photos, "\(counts[0]) new · \(counts[1]) existing" + extra)
            }
        }
        return photos
    }

    var projection: String {
        switch mirror {
        case "streaming": ui("投屏中", "Mirroring")
        case "locked": ui("手机已锁定", "Phone locked")
        case "failed": ui("连接失败", "Connection failed")
        case "protected": ui("当前页面受保护", "Protected screen")
        case "no_video": ui("暂未收到画面", "No video yet")
        case "connecting": ui("正在连接…", "Connecting…")
        case "stopping": ui("正在断开…", "Disconnecting…")
        default:
            switch mirrorBlock {
            case "PROTECTED": ui("当前页面受保护", "Protected screen")
            case "LOCKED": ui("手机已锁定", "Phone locked")
            case "UNKNOWN": ui("无法识别前台应用", "Couldn’t identify the active app")
            default: waiting ? ui("正在检查手机状态…", "Checking phone status…") : ui("未投屏", "Not mirroring")
            }
        }
    }
}

enum Page: String, CaseIterable {
    case overview = "设备概览", gallery = "手机图库", files = "手机文件"
    case mirror = "手机投屏"
    var title: String {
        switch self {
        case .overview: ui(rawValue, "Overview")
        case .gallery: ui(rawValue, "Phone gallery")
        case .files: ui(rawValue, "Phone files")
        case .mirror: ui(rawValue, "Screen mirror")
        }
    }
    var symbol: String {
        switch self {
        case .overview: "house"
        case .gallery: "photo.on.rectangle"
        case .files: "folder"
        case .mirror: "rectangle.on.rectangle"
        }
    }
}

struct DesktopError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Request: Encodable {
    struct Original: Encodable {
        var album, name: String
        var modified, size: Int64
        init(_ item: MediaAsset) {
            album = item.album; name = item.name; modified = item.modified; size = item.size
        }
    }
    var op: String
    var folder: String?
    var paths: [String]?
    var items: [Original]?
    var destination: String?
    struct ByteRange: Encodable {
        let version: String
        let offset: Int64
        let count: Int
    }
    var range: ByteRange?
    var id: Int = 0
    var session: Int = 0

    var targetName: String?
    var sizes: [Int64]?
    var fromMirror = false
    private enum CodingKeys: String, CodingKey {
        case op, folder, paths, items, destination, range, id, session, targetName
    }
    var count: Int { items?.count ?? paths?.count ?? 0 }

    func subset(_ indices: [Int]) -> Request {
        var copy = self
        if let items { copy.items = indices.map { items[$0] } }
        if let paths { copy.paths = indices.map { paths[$0] } }
        if let sizes { copy.sizes = indices.map { sizes[$0] } }
        return copy
    }

    func label(_ index: Int) -> String {
        if let items { return items[index].album + " / " + items[index].name }
        return paths.map { ($0[index] as NSString).lastPathComponent } ?? ""
    }
}

private struct Event: Decodable {
    var id: Int?
    var error: String?
    var show: Bool?
    var progressID, dropSession: Int?
    var byteCount: Int64?
    var droppedPaths: [String]?
    var galleryDrop: Bool?
    var conflictToken: Int?
    var choice: String?
    var applyAll: Bool?
    var notice: String?
}
private struct Reply<T: Decodable>: Decodable { let value: T }

enum TransferOutcome: Equatable { case complete, partial, failed }

struct TransferReceipt: Decodable {
    let succeeded: Int
    let total: Int
    let lastError: String
    let cancelled: Bool
    var conflict: Bool?

    func outcome(expected: Int) -> TransferOutcome {
        guard expected > 0, total == expected, succeeded >= 0, succeeded <= total else { return .failed }
        if cancelled || !lastError.isEmpty || succeeded < total {
            return succeeded > 0 ? .partial : .failed
        }
        return .complete
    }

    func message(expected: Int) -> String {
        let result = outcome(expected: expected)
        let summary: String
        switch result {
        case .complete: summary = ui("已传输 \(succeeded) 项", succeeded == 1 ? "Transferred 1 item" : "Transferred \(succeeded) items")
        case .partial: summary = ui("已传输 \(succeeded)/\(total) 项", "Transferred \(succeeded) of \(total) items")
        case .failed: summary = ui("传输未完成（\(succeeded)/\(total)）", "Transfer incomplete (\(succeeded)/\(total))")
        }
        if !lastError.isEmpty { return summary + " · " + lastError }
        if cancelled { return summary + " · " + ui("已取消", "Cancelled") }
        return summary
    }
}

// Keep decoded values on the UI side of the pipe so a revisit doesn't even
// have to wait for the device worker or JSON decoding. Share outstanding reads.
@MainActor
final class BrowserIndex<Item> {
    private struct Snapshot {
        let items: [Item]
        let time: ContinuousClock.Instant
    }
    private var snapshots: [String: Snapshot] = [:]
    private var active: [String: Task<[Item], Error>] = [:]

    func cached(_ key: String, now: ContinuousClock.Instant = .now) -> [Item]? {
        guard let s = snapshots[key], s.time.duration(to: now) < .seconds(60) else { return nil }
        return s.items
    }

    func read(_ key: String, now: ContinuousClock.Instant = .now,
              load: @escaping @MainActor () async throws -> [Item]) async throws -> [Item] {
        try Task.checkCancellation()
        if let s = snapshots[key], s.time.duration(to: now) < .seconds(8) { return s.items }
        if let task = active[key] { return try await task.value }
        let task = Task {
            defer { if !Task.isCancelled { active[key] = nil } }
            do {
                try Task.checkCancellation()
                let items = try await load()
                try Task.checkCancellation()
                snapshots[key] = Snapshot(items: items, time: .now)
                if snapshots.count > 32, let oldest = snapshots.min(by: { $0.value.time < $1.value.time }) {
                    snapshots[oldest.key] = nil
                }
                return items
            } catch {
                try Task.checkCancellation()
                snapshots[key] = nil
                throw error
            }
        }
        active[key] = task
        return try await task.value
    }

    func clear() {
        for task in active.values { task.cancel() }
        active.removeAll()
        snapshots.removeAll()
    }
}

// Only directories from this protocol are disposable. Never infer ownership
// from a legacy filename, a download path or a date alone.
enum Scratch {
    // Leave the same free-space reserve as automatic Photos imports.
    static func checkSpace(_ bytes: Int64, available: Int64? = nil) throws {
        let space = available ?? (try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init)
        guard bytes >= 0, let space, bytes <= space - 1_073_741_824 else {
            throw DesktopError(ui("Mac 临时存储空间不足", "Not enough temporary space on this Mac"))
        }
    }

    static func location(clipboard: Bool = false, root: URL = FileManager.default.temporaryDirectory,
                         pid: pid_t = getpid()) -> URL {
        let kind = clipboard ? "paste" : "work"
        return root.appendingPathComponent("ScreenMoor-v1-\(kind)-\(pid)-\(UUID())", isDirectory: true)
    }

    static func reap(in root: URL = FileManager.default.temporaryDirectory, exiting: Bool = false,
                     clipboard: Int, now: Date = Date()) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("ScreenMoor-v1-") {
            let parts = url.lastPathComponent.split(separator: "-", maxSplits: 4, omittingEmptySubsequences: false)
            guard parts.count == 5, ["work", "paste"].contains(parts[2]),
                  let pid = pid_t(parts[3]), pid > 0, UUID(uuidString: String(parts[4])) != nil,
                  exiting ? pid == getpid() : (kill(pid, 0) == -1 && errno == ESRCH),
                  let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory,
                  attrs[.ownerAccountID] as? UInt32 == getuid(),
                  attrs[.posixPermissions] as? Int == 0o700 else { continue }
            if parts[2] == "paste" {
                guard !exiting, let date = attrs[.modificationDate] as? Date,
                      now.timeIntervalSince(date) >= 3600,
                      !fm.fileExists(atPath: url.appendingPathComponent(".board-\(clipboard)").path) else { continue }
            }
            try? fm.removeItem(at: url)
        }
    }
}

// Only retain private Quick Look copies. A copy opened in another app may be
// edited, so never use the user's Downloads folder as the source of a cache hit.
@MainActor
final class DocumentCache {
    private struct Entry {
        let copy: FilePreview
        let version: String
        let bytes: Int64
        let modified: Date
    }
    private var recent: [(Data, Entry)] = []
    private var pending: [Data: Task<FilePreview, Error>] = [:]

    func read(_ file: PhoneFile, in folder: String,
              version: @escaping @MainActor () async throws -> String,
              fetch: @escaping @MainActor (URL) async throws -> String) async throws -> FilePreview {
        try Task.checkCancellation()
        // Preserve distinct byte spellings on the phone, including Unicode names.
        let key = Data((folder + "/" + file.name).utf8)
        if let task = pending[key] { return try await task.value }
        // The bridge has two document workers. Avoid a backlog of stale
        // selections when the user navigates faster than USB can respond.
        guard pending.count < 4 else {
            throw DesktopError(ui("正在读取其他文件，请稍后重试", "Other files are loading. Try again shortly."))
        }
        let task = Task {
            defer { if !Task.isCancelled { pending[key] = nil } }
            try Task.checkCancellation()
            if let i = recent.firstIndex(where: { $0.0 == key }) {
                let entry = recent.remove(at: i).1
                let current = try await version()
                try Task.checkCancellation()
                if entry.version == current,
                   let attrs = try? FileManager.default.attributesOfItem(atPath: entry.copy.url.path),
                   attrs[.type] as? FileAttributeType == .typeRegular,
                   attrs[.size] as? Int64 == entry.bytes, attrs[.modificationDate] as? Date == entry.modified {
                    remember(key, entry)
                    return entry.copy
                }
            }
            let copy = try FilePreview(file)
            let stamp = try await fetch(copy.url)
            try Task.checkCancellation()
            let attrs = try FileManager.default.attributesOfItem(atPath: copy.url.path)
            if let bytes = attrs[.size] as? Int64, let date = attrs[.modificationDate] as? Date {
                remember(key, Entry(copy: copy, version: stamp, bytes: bytes, modified: date))
            }
            return copy
        }
        pending[key] = task
        return try await task.value
    }

    private func remember(_ key: Data, _ entry: Entry) {
        recent.append((key, entry))
        while recent.count > 24 || recent.reduce(0, { $0 + $1.1.bytes }) > 128 * 1024 * 1024 {
            recent.removeFirst()
        }
    }

    func clear() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        recent.removeAll()
    }
}

@MainActor
final class DesktopModel: ObservableObject {
    @Published private(set) var status = PhoneStatus()
    @Published var usbFileMode: USBFileMode = .unknown
    var needsFileTransferGuide: Bool {
        status.online && !status.multiple && usbFileMode == .other
    }
    @Published private(set) var metrics: DeviceMetrics?
    private(set) var foldedResolution: String?
    @Published private var finishedInitialMetrics = false
    var waitingForOverview: Bool { status.online && status.supported && !finishedInitialMetrics }
    var updatingOverview: Bool { refreshingMetrics && !waitingForOverview }
    @Published var workspaceVisible = true
    @Published private(set) var refreshingMetrics = false
    @Published var page = Page.overview {
        didSet { if page != .overview { versionTaps = 0 } }
    }
    @Published private(set) var developerMode: Bool
    @Published private(set) var versionTaps = 0
    private let preferences: UserDefaults
    private var lastTap = -Double.infinity
    static let tapsRequired = 7
    static let tapTimeout: TimeInterval = 3

    init(preferences: UserDefaults = .standard, input: FileHandle? = nil) {
        self.input = input
        self.preferences = preferences
        developerMode = preferences.bool(forKey: "developerMode")
    }

    func tapSystemVersion(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard page == .overview, status.online, !developerMode else { return }
        versionTaps = time - lastTap < Self.tapTimeout ? versionTaps + 1 : 1
        lastTap = time
        if versionTaps == Self.tapsRequired {
            versionTaps = 0
            developerMode = true
            preferences.set(true, forKey: "developerMode")
        }
    }

    func exitDeveloperMode() {
        developerMode = false
        preferences.removeObject(forKey: "developerMode")
        metrics?.diagnostics = nil
    }

    func clearVersionTaps() { versionTaps = 0 }
    @Published var showingHelp = false

    func selectPage(_ destination: Page) {
        showingHelp = false
        page = destination
        if !transferring { notice = "" }
    }

    @Published var refreshID = UUID()
    @Published private(set) var batch: TransferBatch?
    let transfers = TransferQueue()
    private var activePlan: PendingTransfer?
    private var conflictToken: Int?
    private var visibleReceipt: TransferRecord?
    private struct Visit {
        let id = UUID()
        let date = ContinuousClock.now
        let page: Page
        let gallery: GalleryVisit
        let files: FileVisit
        let history: [TransferRecord]
        var interrupted: [PendingTransfer]
    }
    @Published private var visits: [String: Visit] = [:]
    private var disconnectedVisit: UUID?
    private var expiry: [String: Task<Void, Never>] = [:]

    private func forgetVisit(_ key: String) {
        expiry.removeValue(forKey: key)?.cancel()
        visits[key] = nil
    }

    private var interrupted: [PendingTransfer] {
        guard status.online, let key = status.deviceKey else { return [] }
        return visits[key]?.interrupted ?? []
    }
    var resumable: PendingTransfer? { interrupted.first }
    // While unplugged expose only the gauge, never the previous phone's files.
    var pausedCheckpoint: TransferCheckpoint? {
        guard !status.online, !status.multiple, let disconnectedVisit else { return nil }
        return visits.values.first { $0.id == disconnectedVisit }?.interrupted.first?.checkpoint
    }
    var resumeCount: Int { interrupted.reduce(0) { $0 + $1.request.count } }
    var canEnqueueTransfer: Bool {
        status.online && !closing && (!transferring || activePlan != nil)
            && exportingOriginals == 0 && transfers.waiting.count + interrupted.count < TransferQueue.limit
    }

    func discard(_ plan: PendingTransfer) {
        guard let key = status.deviceKey, resumable?.id == plan.id else { return }
        forgetVisit(key)
    }

    func resume(_ plan: PendingTransfer) async {
        guard resumable?.id == plan.id, !hasActiveWork else { return }
        let plans = interrupted
        discard(plan)
        for pending in plans.dropFirst() { transfers.append(pending) }
        await drain(starting: plan)
    }

    // Visit snapshots stay in memory only. No USB identifier, image or ticket is
    // restored to a different phone, and reconnect never starts a transfer.
    private func rememberVisit() {
        guard !closing, status.online, let key = status.deviceKey, !key.isEmpty else { return }
        var pending = [PendingTransfer]()
        if let activePlan, let batch, !batch.stopping, !batch.unfinished.isEmpty {
            pending.append(PendingTransfer(request: activePlan.request.subset(batch.unfinished), photos: activePlan.photos,
                                           checkpoint: batch.recoveryPoint))
        }
        pending += transfers.waiting
        pending += interrupted
        if visits.count >= 4, visits[key] == nil,
           let oldest = visits.min(by: { $0.value.date < $1.value.date })?.key { forgetVisit(oldest) }
        expiry[key]?.cancel()
        let visit = Visit(page: page, gallery: galleryVisit, files: fileVisit,
                          history: transfers.history, interrupted: pending)
        disconnectedVisit = visit.id
        visits[key] = visit
        let id = visit.id
        expiry[key] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            if self?.visits[key]?.id == id { self?.forgetVisit(key) }
        }
    }

    private func restoreVisit() {
        if status.online { disconnectedVisit = nil }
        guard status.online, let key = status.deviceKey, let visit = visits[key] else { return }
        galleryVisit = visit.gallery
        galleryVisit.needsValidation = true
        fileVisit = visit.files
        transfers.reset(restoring: visit.history)
        if visit.page == .gallery || visit.page == .files { page = visit.page }
        if visit.interrupted.isEmpty { forgetVisit(key) }
    }

    private(set) var galleryVisit = GalleryVisit()
    private(set) var fileVisit = FileVisit()
    @Published private(set) var favorites: [String] = []
    @Published private(set) var fileDestination: String?
    @Published private(set) var galleryDestination: String?
    @Published private var favoriteNames: [String: String] = [:]
    @Published private(set) var undoGeneration = 0
    @Published private(set) var undoCount = 0
    private var undoItems: [UndoMove] = []
    private var undoExpiry: Task<Void, Never>?

    func clearGalleryDestination() { galleryDestination = nil }

    func reveal(_ location: TransferLocation) {
        switch location {
        case .mac(let file):
            if FileManager.default.fileExists(atPath: file.path) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } else {
                notice = ui("找不到保存的文件，可能已移走", "The saved file may have moved.")
            }
        case .folder(let folder):
            guard status.online else { return }
            navigateToFolder(folder)
        case .album(let name):
            guard status.online else { return }
            galleryDestination = name
            if page == .gallery { refresh(.gallery) }
            selectPage(.gallery)
        }
    }

    func favoriteTitle(_ path: String) -> String {
        let short = (path as NSString).lastPathComponent
        let name = favoriteNames[path] ?? short
        let duplicate = favorites.contains { other in
            other != path && (favoriteNames[other] ?? (other as NSString).lastPathComponent) == name
        }
        guard duplicate else { return name }
        let parent = (path as NSString).deletingLastPathComponent
        return name + " · " + (parent.isEmpty ? ui("公共文件", "Shared files") : parent)
    }

    func favoriteAlias(_ path: String) -> String {
        favoriteNames[path] ?? (path as NSString).lastPathComponent
    }

    func renameFavorite(_ folder: String, title: String) {
        guard favorites.contains(folder), let favoriteKey else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 64, trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return }
        favoriteNames[folder] = trimmed.isEmpty || trimmed == (folder as NSString).lastPathComponent ? nil : trimmed
        preferences.set(favoriteNames, forKey: favoriteKey + ".names")
    }

    func moveFavorite(_ folder: String, to other: String, session: UUID) {
        guard session == cacheID, let favoriteKey, folder != other,
              let i = favorites.firstIndex(of: folder), let j = favorites.firstIndex(of: other) else { return }
        var updated = favorites
        updated.insert(updated.remove(at: i), at: j)
        favorites = updated
        preferences.set(favorites, forKey: favoriteKey)
    }


    private var favoriteKey: String? {
        status.deviceKey.map { "favoriteFolders." + $0 }
    }

    func pin(_ folder: String, session: UUID) {
        guard session == cacheID, status.online, !folder.isEmpty,
              folder.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ Self.validFileComponent(String($0)) }) else { return }
        guard favorites.count < 20 || favorites.contains(folder) else {
            notice = ui("侧栏已收藏 20 个文件夹，请先移出不常用的项目", "The sidebar has 20 folders. Remove one to add another.")
            return
        }
        favorites = [folder] + favorites.filter { $0 != folder }
        if let favoriteKey { preferences.set(favorites, forKey: favoriteKey) }
    }

    func unpin(_ folder: String) {
        renameFavorite(folder, title: "")
        favorites.removeAll { $0 == folder }
        if let favoriteKey { preferences.set(favorites, forKey: favoriteKey) }
    }

    func openFavorite(_ folder: String) {
        guard status.online, favorites.contains(folder) else { return }
        navigateToFolder(folder)
    }

    private func navigateToFolder(_ folder: String) {
        if page == .files && !showingHelp { fileDestination = folder }
        else { fileVisit.history.open(folder); selectPage(.files) }
    }

    func clearDestination() { fileDestination = nil }

    func refresh(_ item: Page) {
        guard status.online else { retry(); return }
        guard item != .mirror else { return }
        if item == .files { clearFiles() }
        if item == .gallery {
            galleryIndex.clear()
            action("discard-gallery-index")
        }
        if !showingHelp && page == item { refreshID = UUID() }
        else { selectPage(item) }
    }

    @Published var sidebar = true
    @Published var transferring = false
    @Published var preparingPhotos: String?
    @Published private var exportingOriginals = 0

    var backgroundActivity: String? {
        if let preparingPhotos { return preparingPhotos }
        if exportingOriginals > 0 && !transferring { return ui("正在保存原件", "Saving originals") }
        guard status.online && status.syncing else { return nil }
        return syncProgress
    }

    var syncProgress: String {
        status.photos
            .replacingOccurrences(of: "请在 macOS 弹窗中允许完全访问照片，以便去重", with: ui("请在 macOS 弹窗中允许完全访问照片，以便去重", "Allow full Photos access in the macOS prompt to check for duplicates"))
            .replacingOccurrences(of: "正在检查手机图库", with: ui("正在检查手机图库", "Checking the phone gallery"))
            .replacingOccurrences(of: "正在核对 Apple 照片中的原件", with: ui("正在核对 Apple 照片中的原件", "Checking originals in Apple Photos"))
            .replacingOccurrences(of: "正在核对 Apple 照片", with: ui("正在核对 Apple 照片", "Checking Apple Photos"))
            .replacingOccurrences(of: "正在同步到 Apple 照片", with: ui("正在同步到 Apple 照片", "Syncing to Apple Photos"))
            .replacingOccurrences(of: "新增", with: ui("新增", "New"))
    }
    private var activeFileCopies = 0
    let galleryCopy = PassthroughSubject<Void, Never>()
    private var batchTransferActive = false
    @Published var notice = "" {
        didSet { if transferOutcome != nil { transferOutcome = nil } }
    }
    // Only the operation that produced the visible notice sets its icon state.
    @Published private(set) var transferOutcome: TransferOutcome?
    @Published var detecting = false
    @Published var failed = false
    private(set) var cacheID = UUID()
    let folderIndex = BrowserIndex<PhoneFile>()
    private let documents = DocumentCache()
    private var mediaPages: (path: Data, version: String, cache: StreamPages)?
    func clearFiles() {
        folderIndex.clear()
        documents.clear()
        mediaPages = nil
    }
    let galleryIndex = BrowserIndex<MediaAsset>()
    var importedPreviews: any ImportedPreviewSource = ImportedPreviews()
    private(set) lazy var previews = makePreviews()
    private func makePreviews() -> PreviewStore {
        PreviewStore { [weak self, cacheID] asset, edge in
            guard let self, self.cacheID == cacheID else { return nil }
            return try? await self.preview(asset, edge: edge)
        }
    }
    var show: (() -> Void)?
    private let events = USBEvents()
    private var nativeUSB = true
    private var requested = false
    private(set) var backgroundUpdatePending = false
    private var closing = false
    private var awaitingExit: (() -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private let writes = DispatchQueue(label: "ScreenMoor.Host")
    private var lastID = 0
    private var requests: [Int: CheckedContinuation<Data, Error>] = [:]

    static var core: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ScreenMoor Mirror.app/Contents/MacOS/ScreenMoorCore")
    }

    func start(backgroundUpdate: Bool = false) {
        backgroundUpdatePending = backgroundUpdate
        events.fileModeChanged = { [weak self] in self?.usbFileMode = $0 }
        var first = true
        let ok = events.start { [weak self] count in
            guard let self else { return }
            if first {
                first = false
                if self.backgroundUpdatePending { return }
            }
            self.backgroundUpdatePending = false
            self.attachment(count)
        }
        if !ok {
            nativeUSB = false
            if !backgroundUpdate { attachment(1) }
        }
    }

    func resumeInitialConnection() {
        guard backgroundUpdatePending else { return }
        backgroundUpdatePending = false
        attachment(nativeUSB ? events.sessions.count : 1)
    }

    func attachment(_ count: Int) {
        guard !closing else { return }
        requested = count > 0
        reset()
        detecting = requested
        failed = false
        if process != nil { finishCore() }
        else if requested { launch() }
    }

    private func reset() {
        rememberVisit()
        transfers.reset()
        clearUndo()
        activePlan = nil
        conflictToken = nil
        batchTransferActive = false
        transferring = activeFileCopies > 0
        let old = requests
        requests.removeAll()
        for call in old.values { call.resume(throwing: DesktopError(ui("手机连接已改变", "Phone connection changed"))) }
        cacheID = UUID()
        galleryVisit = GalleryVisit()
        fileVisit = FileVisit()
        fileDestination = nil
        galleryDestination = nil
        favoriteNames = [:]
        favorites = []
        dismissBatch()
        clearFiles()
        galleryIndex.clear()
        previews = makePreviews()
        importedPreviews = ImportedPreviews()
        imageSources.removeAllObjects()
        movies.removeAll()
        loadingMovies.removeAll()
        versionTaps = 0
        foldedResolution = nil
        metrics = nil
        finishedInitialMetrics = false
        refreshingMetrics = false
        preparingPhotos = nil
        exportingOriginals = 0
        status = PhoneStatus()
        page = .overview
        notice = ""
    }

    private func launch() {
        guard process == nil, requested, !closing else { return }
        failed = false
        detecting = true
        let task = Process(), stdin = Pipe(), stdout = Pipe()
        task.environment = ProcessInfo.processInfo.environment.merging(
            ["SCREENMOOR_THEME": Self.theme,
             "SCREENMOOR_LANGUAGE": InterfaceSettings.shared.effectiveLanguage.rawValue,
             "SCREENMOOR_REDUCE_MOTION": String(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)]) { _, current in current }
        task.executableURL = Self.core
        task.arguments = [nativeUSB ? "--desktop" : "--desktop-fallback"]
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async { self?.exited(task) }
        }
        do { try task.run() }
        catch {
            detecting = false
            failed = true
            notice = ui("未能启动手机连接服务", "Could not start the connection service")
            return
        }
        process = task
        input = stdin.fileHandleForWriting
        // Read and frame newline-delimited messages away from the UI thread.
        let stream = stdout.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.readEvents(stream) { [weak self] data in
                DispatchQueue.main.async { [weak self] in
                    guard self?.process === task, self?.input != nil else { return }
                    self?.receive(data)
                }
            }
        }
    }

    // FileHandle.read(upToCount:) can wait for a full buffer on Darwin pipes.
    // Deliver small status lines immediately, even while the peer keeps its pipe open.
    nonisolated static func readEvents(_ stream: FileHandle, deliver: (Data) -> Void) {
        var buffer = Data()
        while true {
            let chunk = stream.availableData
            guard !chunk.isEmpty else { return }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                if line.starts(with: [83, 77, 32]) { deliver(Data(line.dropFirst(3))) }
                buffer.removeSubrange(...end)
            }
        }
    }

    private static var theme: String {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
    }

    func languageChanged() {
        guard let pipe = input else { return }
        let data = Data("{\"op\":\"language-\(InterfaceSettings.shared.effectiveLanguage.rawValue)\"}\n".utf8)
        writes.async { try? pipe.write(contentsOf: data) }
    }

    func appearanceChanged() {
        guard let pipe = input else { return }
        let data = Data("{\"op\":\"theme-\(Self.theme)\"}\n".utf8)
        writes.async { try? pipe.write(contentsOf: data) }
    }

    func retry() {
        guard !status.online, !transferring, !closing else { return }
        if nativeUSB { events.rescan() }
        else { attachment(1) }
    }

    func receive(_ data: Data) {
        let decoder = JSONDecoder()
        guard let event = try? decoder.decode(Event.self, from: data) else { return }
        if let wire = event.progressID, let bytes = event.byteCount {
            if batch?.wireID == wire { batch?.sample(bytes) }
        } else if let token = event.conflictToken, let choice = event.choice {
            guard token == conflictToken, let batch, batch.conflict != nil else { return }
            let all = event.applyAll == true
            switch choice {
            case "skip": batch.choose(.skip, applyAll: all)
            case "keep": batch.choose(.keepBoth, applyAll: all)
            case "stop": batch.choose(.stop)
            default:
                guard choice.hasPrefix("name:") else { return }
                let name = String(choice.dropFirst(5))
                guard TransferBatch.validName(name), batch.conflict?.name != name else {
                    mirrorFeedback(ui("名称无效，请在工作台修改", "Invalid name. Edit in the workspace."))
                    return
                }
                batch.choose(.named(name))
            }
        } else if let paths = event.droppedPaths, event.dropSession == status.session, status.online, !paths.isEmpty {
            let session = cacheID
            let gallery = event.galleryDrop == true
            Task {
                guard session == cacheID else { return }
                await transfer(Request(op: gallery ? "upload-gallery" : "upload",
                                       folder: gallery ? "ScreenMoor" : "Download",
                                       paths: paths, fromMirror: true))
            }
        } else if let id = event.id {
            let continuation = requests.removeValue(forKey: id)
            if let error = event.error {
                if let continuation { continuation.resume(throwing: DesktopError(error)) }
                else if id == 0 { notice = error }
            } else { continuation?.resume(returning: data) }
        } else if event.show == true { show?() }
        else if let note = event.notice { notice = note }
        else if let state = try? decoder.decode(PhoneStatus.self, from: data) {
            if status.session != state.session || (status.online && status.deviceKey != state.deviceKey) { reset() }
            let switched = status.deviceKey != state.deviceKey
            status = state
            if switched {
                favorites = favoriteKey.flatMap { preferences.stringArray(forKey: $0) } ?? []
                favoriteNames = favoriteKey.flatMap { preferences.dictionary(forKey: $0 + ".names") as? [String: String] } ?? [:]
                restoreVisit()
            }
            detecting = requested && !state.online && !state.multiple && nativeUSB
        }
    }

    private func exited(_ task: Process) {
        guard process === task else { return }
        let unexpected = input != nil
        input = nil
        process = nil
        if closing {
            awaitingExit?()
            awaitingExit = nil
        } else if unexpected {
            reset()
            detecting = false
            failed = true
            notice = ui("连接服务已退出，可重新连接", "Connection service stopped. Reconnect to retry.")
        } else if requested { launch() }
    }

    private func finishCore() {
        guard let pipe = input else { return }
        input = nil
        writes.async { try? pipe.close() }
    }

    func shutdown(_ completion: @escaping () -> Void) -> Bool {
        closing = true
        guard process != nil else { return true }
        awaitingExit = completion
        finishCore()
        return false
    }

    private func send(_ command: Request) throws {
        guard let pipe = input, status.online else { throw DesktopError(ui("请先连接手机", "Connect a phone first")) }
        var request = command
        request.session = status.session
        var packet = try JSONEncoder().encode(request)
        packet.append(10)
        let data = packet
        writes.async { try? pipe.write(contentsOf: data) }
    }

    func syncPhotos() {
        guard status.supported else { return }
        action(status.syncing ? "pause-sync" : "sync-if-idle")
    }

    func action(_ op: String) {
        if !transferring { notice = "" }
        do { try send(Request(op: op)) }
        catch { notice = error.localizedDescription }
    }

    private func query<T: Decodable>(_ command: Request) async throws -> T {
        try Task.checkCancellation()
        lastID += 1
        var req = command
        req.id = lastID
        if ["upload", "upload-gallery", "export", "download"].contains(req.op) { batch?.wireID = lastID }
        let bytes = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Data, Error>) in
            do {
                try send(req)
                requests[req.id] = reply
            } catch { reply.resume(throwing: error) }
        }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(Reply<T>.self, from: bytes).value
        }.value
    }

    func refreshMetrics() async {
        guard workspaceVisible, status.online, status.supported, page == .overview, !refreshingMetrics else { return }
        let session = cacheID
        refreshingMetrics = true
        let developer = developerMode
        let snapshot: DeviceMetrics? = try? await query(Request(op: developer ? "developer-metrics" : "metrics"))
        guard session == cacheID else { return }
        refreshingMetrics = false
        guard !Task.isCancelled, developer == developerMode else { return }
        // Fall back to identity details on first failure, keep the last snapshot on later failures.
        if let snapshot {
            if let resolution = snapshot.foldedResolution { foldedResolution = resolution }
            metrics = snapshot
        }
        finishedInitialMetrics = true
    }

    private struct GalleryReply: Decodable {
        let items: [MediaAsset]
        let recheck: Bool
    }

    func gallery(showSnapshot: ([MediaAsset]) -> Void) async throws -> [MediaAsset] {
        // Refresh the Photos snapshot alongside each fresh USB index.
        importedPreviews = ImportedPreviews()
        let session = cacheID
        let first: GalleryReply = try await query(Request(op: "gallery"))
        try Task.checkCancellation()
        guard session == cacheID else { throw CancellationError() }
        if !first.recheck { return first.items }
        // A connection scan is single-use. The next request reads the device.
        showSnapshot(first.items)
        let latest: GalleryReply = try await query(Request(op: "gallery"))
        return latest.items
    }
    func files(_ folder: String) async throws -> [PhoneFile] { try await query(Request(op: "files", folder: folder)) }

    // Only retain a small working set of compressed bytes in memory for switching
    // from a tile to its detail view. Originals for export always come from USB.
    private let imageSources: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 24
        return cache
    }()

    nonisolated static func thumbnail(_ source: URL, edge: Int) throws -> CGImage {
        try thumbnail(CGImageSourceCreateWithURL(source as CFURL, nil), edge: edge)
    }

    nonisolated static func thumbnail(_ source: CGImageSource?, edge: Int) throws -> CGImage {
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let data = source,
              let image = CGImageSourceCreateThumbnailAtIndex(data, 0, options as CFDictionary)
        else { throw DesktopError(ui("此格式暂时无法预览，请保存原件", "Preview unavailable. Save the original.")) }
        return image
    }

    // Share a USB read between a visible tile and the player. Keep at most
    // two recent files here. An open player retains its own copy until closed.
    private var movies: [(String, FilePreview)] = []
    private var loadingMovies: [String: Task<FilePreview, Error>] = [:]

    func movie(_ asset: MediaAsset) async throws -> FilePreview {
        try await movie(asset) { url in
            let _: Bool = try await self.query(Request(op: "preview", items: [.init(asset)], destination: url.path))
        }
    }

    func movie(_ asset: MediaAsset, read: @escaping @MainActor (URL) async throws -> Void) async throws -> FilePreview {
        guard asset.video, asset.canPreview else { throw CancellationError() }
        let session = cacheID
        // Three poster reads and a player can be in flight during a page turn.
        // Wait on an existing read instead of treating a busy queue as a broken video.
        while true {
            guard !Task.isCancelled, session == cacheID else { throw CancellationError() }
            if let cached = movies.first(where: { $0.0 == asset.id }) { return cached.1 }
            if let task = loadingMovies[asset.id] { return try await task.value }
            guard loadingMovies.count >= 4, let pending = loadingMovies.values.first else { break }
            _ = await pending.result
        }
        let task = Task {
            defer { if session == cacheID { loadingMovies[asset.id] = nil } }
            let file = try FilePreview(PhoneFile(name: "preview." + (asset.name as NSString).pathExtension,
                                                 directory: false, size: asset.size))
            try await read(file.url)
            guard session == cacheID else { throw CancellationError() }
            if movies.count == 2 { movies.removeFirst() }
            movies.append((asset.id, file))
            return file
        }
        loadingMovies[asset.id] = task
        return try await task.value
    }

    static func poster(_ file: FilePreview, edge: Int) async throws -> CGImage {
        defer { withExtendedLifetime(file) {} }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: edge, height: edge)
        return try await generator.image(at: .zero).image
    }

    func preview(_ asset: MediaAsset, edge: Int) async throws -> NSImage {
        let session = cacheID
        if asset.video {
            let frame = try await Self.poster(movie(asset), edge: edge)
            guard session == cacheID else { throw CancellationError() }
            return NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
        }
        let key = asset.id as NSString
        if edge == PreviewStore.tileEdge, asset.receipt != nil, imageSources.object(forKey: key) == nil {
            let tile = await importedPreviews.thumbnail(asset, edge: edge)
            guard session == cacheID else { throw CancellationError() }
            if let tile { return tile }
        }
        let cg: CGImage
        if let bytes = imageSources.object(forKey: key) as Data? {
            cg = try await Task.detached(priority: .userInitiated) {
                try Self.thumbnail(CGImageSourceCreateWithData(bytes as CFData, nil), edge: edge)
            }.value
        } else {
            try Scratch.checkSpace(asset.size)
            let dir = Scratch.location()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = dir.appendingPathComponent("original")
            let _: Bool = try await query(Request(op: "preview", items: [.init(asset)], destination: file.path))
            let result = try await Task.detached(priority: .userInitiated) { () -> (CGImage, Data?) in
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8 * 1024 * 1024,
                   let bytes = try? Data(contentsOf: file, options: .uncached) {
                    let image = try Self.thumbnail(CGImageSourceCreateWithData(bytes as CFData, nil), edge: edge)
                    return (image, bytes)
                }
                return (try Self.thumbnail(file, edge: edge), nil)
            }.value
            if let bytes = result.1, session == cacheID {
                imageSources.setObject(bytes as NSData, forKey: key, cost: bytes.count)
            }
            cg = result.0
        }
        guard session == cacheID else { throw CancellationError() }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    func copyToFinder(_ items: [MediaAsset], session: UUID, change: Int) async {
        guard session == cacheID, !transferring, !items.isEmpty else { return }
        transferOutcome = nil
        batchTransferActive = true
        transferring = true
        defer {
            if session == cacheID {
                batchTransferActive = false
                transferring = activeFileCopies > 0
            }
        }
        do {
            try await FinderClipboard.copy(items, board: .general, change: change) { index, asset, url in
                guard session == self.cacheID else { throw CancellationError() }
                self.notice = ui("正在复制原件 \(index + 1)/\(items.count)…", "Copying originals \(index + 1)/\(items.count)…")
                try await self.copyAsset(asset, to: url, session: session)
            }
            guard session == cacheID else { return }
            notice = ui("已复制 \(items.count) 项，可在访达按 ⌘V 粘贴", "Copied \(items.count). Press ⌘V in Finder to paste.")
            transferOutcome = .complete
        } catch {
            if session == cacheID {
                notice = error.localizedDescription
                transferOutcome = .failed
            }
        }
    }

    func dismissBatch() {
        batch?.abandon()
        batch = nil
        visibleReceipt = nil
    }

    func dismissRecord(_ id: UUID) {
        transfers.dismiss(id)
        if visibleReceipt?.id == id { dismissBatch() }
    }

    func retryFailures(_ result: TransferBatch) async {
        guard batch === result, result.finished else { return }
        await retryTransfer(result.id)
    }

    func retryTransfer(_ id: UUID) async {
        let entry = visibleReceipt?.id == id ? visibleReceipt : transfers.history.first { $0.id == id }
        guard let retry = entry?.retry, canEnqueueTransfer else { return }
        dismissRecord(id)
        await transfer(retry.request, staged: retry.photos)
    }

    func stopCurrent(_ result: TransferBatch) {
        guard batch === result, activePlan != nil, let wire = result.interrupt() else { return }
        do { try send(Request(op: "cancel-transfer", id: wire)) }
        catch { notice = error.localizedDescription }
    }

    private func mirrorFeedback(_ message: String) {
        try? send(Request(op: "mirror-feedback", destination: message))
    }

    private func transfer(_ request: Request, staged: StagedPhotos? = nil) async {
        guard status.online, request.count > 0 else { return }
        guard canEnqueueTransfer else {
            notice = transfers.waiting.count + interrupted.count >= TransferQueue.limit
                ? ui("队列已满，请先处理已有任务", "Queue full. Finish or remove a transfer first.")
                : ui("请等待当前文件操作完成", "Wait for the current file operation.")
            if request.fromMirror { mirrorFeedback(notice) }
            return
        }
        let plan = PendingTransfer(request: request, photos: staged)
        if activePlan != nil {
            if transfers.append(plan), request.fromMirror {
                mirrorFeedback(ui("已排队 · 前方 \(transfers.waiting.count) 批", "Queued · \(transfers.waiting.count) ahead"))
            }
            return
        }
        await drain(starting: plan)
    }

    // One writer per device. An old worker must not consume a newly connected phone's queue.
    private func drain(starting first: PendingTransfer) async {
        let session = cacheID
        batchTransferActive = true
        transferring = true
        var next: PendingTransfer? = first
        while let plan = next {
            activePlan = plan
            await perform(plan, session: session)
            guard session == cacheID else { return }
            next = transfers.next()
        }
        activePlan = nil
        batchTransferActive = false
        transferring = activeFileCopies > 0
    }

    private func clearConflict() {
        if let token = conflictToken {
            try? send(Request(op: "clear-conflict", id: token))
            conflictToken = nil
        }
    }

    private func perform(_ plan: PendingTransfer, session: UUID) async {
        var req = plan.request
        let result = TransferBatch(total: req.count, destination: req.destination.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }, checkpoint: plan.checkpoint)
        dismissBatch()
        batch = result
        notice = ""
        if req.fromMirror { mirrorFeedback(ui("正在传输 \(req.count) 项", "Transferring \(req.count) items")) }
        req.sizes = await plan.request.transferSizes()
        guard session == cacheID else { return }
        result.prepare(req.sizes)
        await result.perform(isCurrent: { session == self.cacheID }, name: req.label) { index in
            var item = req.subset([index])
            let file = item.items?.first?.name ?? req.label(index)
            defer { if session == self.cacheID { self.clearConflict() } }
            return try await result.resolve(file, onConflict: { name in
                guard req.fromMirror, let token = result.wireID else { return }
                self.conflictToken = token
                try? self.send(Request(op: "resolve-conflict",
                                       destination: result.remaining > 1 ? "multiple" : "single",
                                       id: token, targetName: name))
            }) { target in
                guard session == self.cacheID else { throw CancellationError() }
                self.clearConflict()
                item.targetName = target
                let receipt: TransferReceipt = try await self.query(item)
                guard session == self.cacheID else { throw CancellationError() }
                if receipt.outcome(expected: 1) == .complete {
                    result.lastName = target ?? file
                    result.lastSaved = TransferLocation(request: item, name: target ?? file)
                }
                return receipt
            }
        }
        guard session == cacheID else { return }
        if req.fromMirror {
            let count = result.completedCount, total = result.originalCount
            mirrorFeedback(count == total ? ui("已传输 \(count) 项", "Transferred \(count) items")
                           : ui("已传输 \(count)/\(total) 项，详情见工作台",
                                "Transferred \(count)/\(total). See workspace."))
        }
        var retry: PendingTransfer?
        if !result.failures.isEmpty {
            let failed = req.subset(result.failures.map(\.id))
            retry = PendingTransfer(request: failed, photos: plan.photos)
            plan.photos?.keepOnly(Set(failed.paths ?? []))
        }
        let record = TransferRecord(id: result.id, name: result.lastName.isEmpty ? req.label(0) : result.lastName,
                                    total: result.originalCount, succeeded: result.completedCount, location: result.lastSaved,
                                    retry: retry, error: result.failures.first?.reason)
        transfers.record(record)
        visibleReceipt = record
        if result.complete && transfers.waiting.isEmpty {
            Task { [weak self, weak result] in
                try? await Task.sleep(for: .seconds(5))
                if let result, self?.batch === result { self?.dismissBatch() }
            }
        }
        if req.op == "upload" { clearFiles() }
        if req.op == "upload-gallery" { galleryIndex.clear() }
        if (req.op == "upload" && page == .files) || (req.op == "upload-gallery" && page == .gallery) {
            refreshID = UUID()
        }
    }

    func showTransferReceipt(_ receipt: TransferReceipt, expected: Int) {
        notice = receipt.message(expected: expected)
        transferOutcome = receipt.outcome(expected: expected)
    }

    private struct UndoMove: Decodable {
        let sourceFolder, sourceName, destinationFolder, destinationName, version: String
    }
    private struct EditReceipt: Decodable {
        let done: Bool
        let undo: [UndoMove]
        let error: String?
    }

    func clearUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undoItems = []
        undoCount = 0
    }

    private func offerUndo(_ items: [UndoMove]) {
        clearUndo()
        guard !items.isEmpty else { return }
        undoItems = items
        undoCount = items.count
        undoExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.clearUndo()
        }
    }

    func undoLastFileEdit() async {
        guard status.online, !hasActiveWork, !undoItems.isEmpty else { return }
        let session = cacheID, items = undoItems
        clearUndo()
        batchTransferActive = true
        transferring = true
        notice = ui("正在撤销…", "Undoing…")
        defer {
            if session == cacheID {
                batchTransferActive = false
                transferring = activeFileCopies > 0
                clearFiles()
                undoGeneration += 1
            }
        }
        var done = 0
        do {
            for move in items.reversed() {
                guard session == cacheID else { return }
                let ok: Bool = try await query(Request(op: "file-undo", folder: move.destinationFolder,
                        paths: [move.destinationName], destination: move.sourceFolder,
                        range: .init(version: move.version, offset: 0, count: 0), targetName: move.sourceName))
                guard ok else { throw DesktopError(ui("项目已改变", "Item changed")) }
                done += 1
            }
            if session == cacheID { notice = ui("已撤销 \(done) 项", "Undid \(done) changes") }
        } catch {
            if session == cacheID {
                notice = ui("已撤销 \(done)/\(items.count) 项", "Undid \(done)/\(items.count) changes")
                    + " · " + error.localizedDescription
            }
        }
    }

    func editFiles(_ edit: FileEdit, in folder: String, session: UUID) async -> Bool {
        guard session == cacheID, status.online, !transferring else { return false }
        let request: Request
        switch edit {
        case .create(let name): request = Request(op: "file-create", folder: folder, paths: [name])
        case .rename(let file, let name):
            request = Request(op: "file-rename", folder: folder, paths: [file.name], destination: name)
        case .copy(let files, let from, let to):
            request = Request(op: "file-copy", folder: from, paths: files.map(\.name), destination: to)
        case .move(let files, let from, let to):
            request = Request(op: "file-move", folder: from, paths: files.map(\.name), destination: to)
        case .delete(let files):
            guard !files.isEmpty, !files.contains(where: \.directory) else { return false }
            request = Request(op: "file-delete", folder: folder, paths: files.map(\.name))
        }
        batchTransferActive = true
        transferring = true
        clearUndo()
        notice = ui("正在更新手机文件…", "Updating phone files…")
        defer {
            if session == cacheID {
                batchTransferActive = false
                transferring = activeFileCopies > 0
                clearFiles()
            }
        }
        do {
            if request.op == "file-rename" || request.op == "file-move" {
                let result: EditReceipt = try await query(request)
                guard session == cacheID else { return false }
                offerUndo(result.undo)
                notice = result.error ?? (result.undo.count < request.count
                    ? ui("部分项目无法安全撤销", "Some items cannot be safely undone.") : "")
                return result.done
            }
            let done: Bool = try await query(request)
            guard session == cacheID else { return false }
            notice = ""
            return done
        } catch {
            if session == cacheID { notice = error.localizedDescription }
            return false
        }
    }

    static func validFileComponent(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !value.hasPrefix(".") && !value.contains("/") &&
        !value.contains("\\") && !value.contains(":") &&
        !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private func validateFile(_ file: PhoneFile, in folder: String, session: UUID) throws {
        guard session == cacheID, status.online else { throw DesktopError(ui("手机连接已改变", "Phone connection changed")) }
        guard Self.validFileComponent(file.name),
              folder.isEmpty || folder.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ Self.validFileComponent(String($0)) })
        else { throw DesktopError(ui("文件或文件夹名称无效", "Invalid file or folder name")) }
    }

    func copyFile(_ file: PhoneFile, from folder: String, to url: URL, session: UUID, opening: Bool = false) async throws {
        try validateFile(file, in: folder, session: session)
        guard !batchTransferActive else { throw DesktopError(ui("请等待传输完成", "Wait for the transfer to finish")) }
        guard url.isFileURL, url.path.hasPrefix("/"),
              file.directory || !url.hasDirectoryPath,
              !url.lastPathComponent.isEmpty else { throw DesktopError(ui("目标文件路径无效", "Invalid destination path")) }
        let progress = ui("正在存到 Mac…", "Saving to Mac…")
        activeFileCopies += 1
        transferring = true
        if activeFileCopies == 1 { notice = progress }
        defer {
            activeFileCopies -= 1
            transferring = batchTransferActive || activeFileCopies > 0
            if !transferring && notice == progress { notice = "" }
        }
        if opening && file.size <= FilePreview.limit {
            let copy = try await previewFile(file, from: folder, session: session)
            try Task.checkCancellation()
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: copy.url, to: url)
            }.value
        } else if file.directory {
            let _: Bool = try await query(Request(op: "download-one", folder: folder,
                                                  paths: [file.name], destination: url.path))
        } else {
            let _: String = try await query(Request(op: "file-open",
                                            folder: folder, paths: [file.name], destination: url.path))
        }
        guard session == cacheID else { throw DesktopError(ui("手机连接已改变", "Phone connection changed")) }
    }

    func streamFile(_ file: PhoneFile, from folder: String, session: UUID) async throws -> PhoneStream {
        try validateFile(file, in: folder, session: session)
        guard !file.directory, PhoneStream.supports(file.name) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let version: String = try await query(Request(op: "file-version", folder: folder, paths: [file.name]))
        guard session == cacheID else { throw CancellationError() }
        guard let size = Int64(version.prefix { $0 != "|" }), size > 0 else {
            throw DesktopError(ui("无法读取媒体文件", "Cannot read this media file"))
        }
        let path = Data((folder + "/" + file.name).utf8)
        let pages: StreamPages
        if let recent = mediaPages, recent.path == path, recent.version == version {
            pages = recent.cache
        } else {
            pages = StreamPages()
            mediaPages = (path, version, pages)
        }
        return try PhoneStream(name: file.name, size: size, pages: pages) { [weak self] offset, count in
            guard let self else { throw CancellationError() }
            return try await self.readBlock(file, folder: folder, session: session,
                                            range: .init(version: version, offset: offset, count: count))
        }
    }

    private func readBlock(_ file: PhoneFile, folder: String, session: UUID,
                           range: Request.ByteRange) async throws -> Data {
        try Task.checkCancellation()
        guard session == cacheID, status.online else { throw CancellationError() }
        // A private, bounded block keeps binary data out of the JSON event pipe.
        let block = try FilePreview(PhoneFile(name: "block", directory: false, size: Int64(range.count)))
        let _: Bool = try await query(Request(op: "file-range", folder: folder, paths: [file.name],
                                              destination: block.url.path, range: range))
        guard session == cacheID else { throw CancellationError() }
        return try await Task.detached(priority: .userInitiated) {
            try Data(contentsOf: block.url, options: .uncached)
        }.value
    }

    func previewFile(_ file: PhoneFile, from folder: String, session: UUID) async throws -> FilePreview {
        try validateFile(file, in: folder, session: session)
        let copy = try await documents.read(file, in: folder) {
            try await self.query(Request(op: "file-version", folder: folder, paths: [file.name]))
        } fetch: { url in
            let parent = url.deletingLastPathComponent().standardizedFileURL
            let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
            guard parent.deletingLastPathComponent() == temporary,
                  !FileManager.default.isReadableFile(atPath: url.path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: parent.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  let permissions = attributes[.posixPermissions] as? NSNumber,
                  permissions.intValue & 0o077 == 0
            else { throw DesktopError(ui("预览目录必须是私有临时文件夹", "Previews require a private temporary folder")) }
            return try await self.query(Request(op: "file-preview", folder: folder,
                                                paths: [file.name], destination: url.path))
        }
        guard session == cacheID else { throw CancellationError() }
        return copy
    }

    func export(_ selection: [MediaAsset], to folder: URL) async {
        await transfer(Request(op: "export", items: selection.map(Request.Original.init), destination: folder.path))
    }
    func dragOriginals(_ indices: IndexSet, in items: [MediaAsset]) -> [NSFilePromiseProvider] {
        let session = cacheID
        return indices.compactMap { index in
            guard items.indices.contains(index) else { return nil }
            let asset = items[index]
            let file = PhoneFile(name: asset.name, directory: false, size: asset.size)
            return PhoneFilePromise(file) { url in
                guard !self.batchTransferActive else { throw DesktopError(ui("请等待传输完成", "Wait for the transfer to finish")) }
                self.activeFileCopies += 1
                self.transferring = true
                defer {
                    self.activeFileCopies -= 1
                    self.transferring = self.batchTransferActive || self.activeFileCopies > 0
                }
                try await self.copyAsset(asset, to: url, session: session)
            }.provider()
        }
    }

    var hasActiveWork: Bool { transferring || exportingOriginals > 0 || preparingPhotos != nil }

    func copyAsset(_ asset: MediaAsset, to url: URL, session: UUID) async throws {
        guard session == cacheID else { throw CancellationError() }
        guard Self.validFileComponent(asset.name) else { throw DesktopError(ui("文件名无效", "Invalid filename")) }
        exportingOriginals += 1
        defer { if session == cacheID { exportingOriginals -= 1 } }
        let _: Bool = try await query(Request(op: "export-one", items: [Request.Original(asset)], destination: url.path))
        guard session == cacheID else { throw DesktopError(ui("手机连接已改变", "Phone connection changed")) }
    }
    func upload(_ urls: [URL], to folder: String) async {
        await transfer(Request(op: "upload", folder: folder, paths: urls.map(\.path)))
    }
    func uploadGallery(_ urls: [URL], to album: String, staged: StagedPhotos? = nil) async {
        await transfer(Request(op: "upload-gallery", folder: album, paths: urls.map(\.path)), staged: staged)
    }
    func download(_ selection: [PhoneFile], from folder: String, to destination: URL) async {
        await transfer(Request(op: "download", folder: folder, paths: selection.map(\.name), destination: destination.path,
                               sizes: selection.map { $0.directory ? -1 : $0.size }))
    }
}

protocol FinderClipboardItem {
    var name: String { get }
    var size: Int64 { get }
}

extension MediaAsset: FinderClipboardItem {}
extension PhoneFile: FinderClipboardItem {}

@MainActor
enum FinderClipboard {
    static func copy<Item: FinderClipboardItem>(_ items: [Item], board: NSPasteboard, change: Int,
                     write: (Int, Item, URL) async throws -> Void) async throws {
        guard !items.isEmpty else { return }
        let files = FileManager.default
        let folder = Scratch.location(clipboard: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? files.removeItem(at: folder) } }
        func checkClipboard() throws {
            guard board.changeCount == change else {
                throw DesktopError(ui("剪贴板已更改，已取消复制", "Copy cancelled because the clipboard changed."))
            }
        }
        var urls: [NSURL] = []
        for (index, asset) in items.enumerated() {
            try checkClipboard()
            guard DesktopModel.validFileComponent(asset.name) else {
                throw DesktopError(ui("文件名无效", "Invalid filename"))
            }
            let original = folder.appendingPathComponent(asset.name)
            var target = original
            var suffix = 2
            while files.fileExists(atPath: target.path) {
                let stem = original.deletingPathExtension().lastPathComponent
                target = folder.appendingPathComponent("\(stem) \(suffix)").appendingPathExtension(original.pathExtension)
                suffix += 1
            }
            try Scratch.checkSpace(asset.size)
            try await write(index, asset, target)
            guard files.fileExists(atPath: target.path) else { throw CocoaError(.fileNoSuchFile) }
            urls.append(target as NSURL)
        }
        try checkClipboard()
        board.clearContents()
        guard board.writeObjects(urls) else { throw DesktopError(ui("无法写入剪贴板", "Could not write to the clipboard.")) }
        published = true
        // Keep URLs valid for repeated pastes. Allow an in-flight Finder copy to finish.
        let generation = board.changeCount
        try? Data().write(to: folder.appendingPathComponent(".board-\(generation)"), options: .withoutOverwriting)
        Task {
            while board.changeCount == generation { try? await Task.sleep(for: .seconds(10)) }
            try? await Task.sleep(for: .seconds(60))
            try? files.removeItem(at: folder)
        }
    }
}
