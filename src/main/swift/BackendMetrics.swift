import Foundation

// Values in this report are deliberately restricted to non-identifying fields.
// The private device serial appears only in the HDC invocation, never in JSON.
struct BackendMetrics: Encodable, Equatable {
    struct Hardware: Encodable, Equatable {
        let chip: String?
        let maxKHz: Int?
        let width: Int?
        let height: Int?
    }

    struct Cluster: Encodable, Equatable {
        let policy: String?
        let cpus: [Int]
        let minKHz: Int
        let maxKHz: Int
    }

    struct Performance: Encodable, Equatable {
        let clusters: [Cluster]
        let gpuMinHz: Int?
        let gpuMaxHz: Int?
        let board: String?
        let system: String?
        let version: String?
        let abi: String?
    }

    struct Diagnostics: Encodable, Equatable {
        let architecture: String?
        let kernel: String?
        let apiVersion: Int?
        let hardware: String?
        let abi: String?
        let processors: Int?
        let securityPatch: String?
        let hdcVersion: String?
        let health: Int?
        let technology: String?
        let microvolts: Int?
        let virtualWidth: Int?
        let virtualHeight: Int?
        let physicalWidth: Int?
        let physicalHeight: Int?
        let swapTotalKiB: Int?
        let swapFreeKiB: Int?
        let performance: Performance?
    }

    let batteryPercent: Int?
    let chargingStatus: Int?
    let temperatureTenths: Int?
    let storageTotalKiB: Int?
    let storageUsedKiB: Int?
    let storageFreeKiB: Int?
    let memoryTotalKiB: Int?
    let memoryAvailableKiB: Int?
    let width: Int?
    let height: Int?
    let refreshRate: Int?
    let foldStatus: String?
    let systemVersion: String?
    let uptimeMinutes: Int?
    let hardware: Hardware?
    let diagnostics: Diagnostics?

    static func isQuery(_ operation: String) -> Bool {
        operation == "metrics" || operation == "developer-metrics"
    }

    // Keep the emitted markers independent from device output. A failed field
    // leaves only that field empty and never causes unvalidated output to escape.
    static func command(developer: Bool) -> String {
        var parts = [
            "printf 'SM_METRICS_BATTERY\\n'; hidumper -s BatteryService -a '-i'",
            "printf 'SM_METRICS_STORAGE\\n'; df -k /data | while read fs total used free tail; do echo \"$total $used $free\"; done",
            "printf 'SM_METRICS_MEMORY\\n'; cat /proc/meminfo | grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):'",
            "printf 'SM_METRICS_DISPLAY\\n'; hidumper -s DisplayManagerService -a '-a'",
            "printf 'SM_METRICS_OS\\n'; param get const.product.os.dist.version",
            "printf 'SM_METRICS_UPTIME\\n'; uptime -p"
        ]
        if developer {
            parts += [
                "printf 'SM_METRICS_ARCH\\n'; uname -m",
                "printf 'SM_METRICS_KERNEL\\n'; uname -r",
                "printf 'SM_METRICS_API\\n'; param get const.ohos.apiversion",
                "printf 'SM_METRICS_HW\\n'; param get const.product.hardwareversion",
                "printf 'SM_METRICS_ABI\\n'; param get const.product.cpu.abilist",
                "printf 'SM_METRICS_CPU\\n'; nproc",
                "printf 'SM_METRICS_PATCH\\n'; param get const.ohos.version.security_patch",
                "printf 'SM_METRICS_HDC\\n'; param get const.hdc.version"
            ]
        }
        parts.append("printf 'SM_METRICS_END\\n'")
        return parts.joined(separator: "; ")
    }

    static func parse(_ output: String?, developer: Bool, profile: BackendHardwareReport? = nil) -> Self? {
        guard let output, output.utf8.count <= 512 * 1024 else { return nil }
        let sections = BackendMetricParser.sections(output)
        let battery = sections["BATTERY"] ?? ""
        let storage = sections["STORAGE"] ?? ""
        let memory = sections["MEMORY"] ?? ""
        let display = BackendMetricParser.currentDisplay(sections["DISPLAY"] ?? "")
        let panel = display?.text ?? ""

        let percent = BackendMetricParser.number(battery, #"(?m)^\h*capacity:\h*(\d{1,3})\h*$"#, 0...100)
        let charging = BackendMetricParser.number(battery, #"(?m)^\h*chargingStatus:\h*(\d)\h*$"#, 0...3)
        let temperature = BackendMetricParser.number(battery, #"(?m)^\h*temperature:\h*(-?\d{1,4})\h*$"#, -400...1000)
        var storageTotal: Int?, storageUsed: Int?, storageFree: Int?
        for line in storage.split(whereSeparator: \.isNewline) {
            let text = String(line)
            guard BackendMetricParser.matches(text, #"^\h*\d{1,12}\h+\d{1,12}\h+\d{1,12}\h*$"#) else { continue }
            let values = text.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if values.count == 3, values[0] > 0, values[1] <= values[0], values[2] <= values[0] - values[1] {
                (storageTotal, storageUsed, storageFree) = (values[0], values[1], values[2])
            }
            break
        }
        var memoryTotal = BackendMetricParser.positive(memory, #"(?m)^MemTotal:\h*(\d{1,12})\h+kB\h*$"#)
        var memoryAvailable = BackendMetricParser.number(memory, #"(?m)^MemAvailable:\h*(\d{1,12})\h+kB\h*$"#, 0...Int.max)
        if memoryTotal == nil || memoryAvailable == nil || memoryAvailable! > memoryTotal! {
            memoryTotal = nil
            memoryAvailable = nil
        }
        let refresh = BackendMetricParser.number(panel, #"(?m)^\h*RefreshRate:\h*(\d{1,3})\h*$"#, 1...240)
        let fold = BackendMetricParser.fold(panel)
        let version = BackendMetricParser.capture(sections["OS"] ?? "", #"(?m)^(\d{1,3}(?:\.\d{1,4}){1,3})\h*$"#)
        let uptime = BackendMetricParser.uptime(sections["UPTIME"] ?? "")
        let diagnostics = developer ? BackendMetricParser.diagnostics(sections, battery: battery, memory: memory, display: panel, performance: profile?.details) : nil

        if percent == nil, storageTotal == nil, memoryTotal == nil, display == nil, refresh == nil,
           fold == nil, version == nil, uptime == nil, profile?.summary == nil, diagnostics == nil { return nil }
        return Self(batteryPercent: percent, chargingStatus: charging, temperatureTenths: temperature,
                    storageTotalKiB: storageTotal, storageUsedKiB: storageUsed, storageFreeKiB: storageFree,
                    memoryTotalKiB: memoryTotal, memoryAvailableKiB: memoryAvailable,
                    width: display?.width, height: display?.height, refreshRate: refresh,
                    foldStatus: fold, systemVersion: version, uptimeMinutes: uptime,
                    hardware: profile?.summary, diagnostics: diagnostics)
    }
}

struct BackendHardwareReport {
    let summary: BackendMetrics.Hardware?
    let details: BackendMetrics.Performance?

    static func parse(_ output: String?) -> Self? {
        guard let output, !output.isEmpty, output.utf8.count <= 256 * 1024 else { return nil }
        var fields: [String: String] = [:]
        let keys = #"^(?:deviceTypeName|activeMode|board|fullname|daemonPerfVersion|abilist|cpu_cluster_name|cpu_c[1-9]_(?:cluster|min|max)|gpu_(?:min|max)_freq)$"#
        for line in output.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            if BackendMetricParser.matches(key, keys) {
                fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let rawChip = fields["deviceTypeName"] ?? ""
        let chipSuffix = BackendMetricParser.capture(rawChip, #"(?i)^kirin\h*(\d{3,4}[a-z]{0,2}|[a-z]\d{2,3})$"#)
        let chip = chipSuffix.map { "Kirin " + $0.uppercased() }
        let dimensions = BackendMetricParser.groups(fields["activeMode"] ?? "", #"^(\d{3,4})[xX](\d{3,4})$"#)
        let width = dimensions?.count == 2 ? Int(dimensions![0]) : nil
        let height = dimensions?.count == 2 ? Int(dimensions![1]) : nil
        let validSize = width != nil && height != nil && width! >= 240 && height! >= 240
        let policies = (fields["cpu_cluster_name"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        var clusters: [BackendMetrics.Cluster] = []
        var usedCPUs: Set<Int> = []
        for index in 1...9 {
            let prefix = "cpu_c\(index)_"
            guard let ids = BackendMetricParser.valid(fields[prefix + "cluster"], #"^\d{1,2}(?:\h+\d{1,2}){0,63}$"#),
                  let low = BackendMetricParser.valid(fields[prefix + "min"], #"^[1-9]\d{4,6}$"#).flatMap(Int.init),
                  let high = BackendMetricParser.valid(fields[prefix + "max"], #"^[1-9]\d{4,6}$"#).flatMap(Int.init), low <= high
            else { continue }
            let cpus = ids.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            let unique = Set(cpus)
            guard unique.count == cpus.count, unique.isDisjoint(with: usedCPUs) else { continue }
            usedCPUs.formUnion(unique)
            let policy = index <= policies.count ? BackendMetricParser.valid(policies[index - 1], #"^policy\d{1,2}$"#) : nil
            clusters.append(.init(policy: policy, cpus: cpus, minKHz: low, maxKHz: high))
        }
        let gpuLow = BackendMetricParser.valid(fields["gpu_min_freq"], #"^[1-9]\d{6,9}$"#).flatMap(Int.init)
        let gpuHigh = BackendMetricParser.valid(fields["gpu_max_freq"], #"^[1-9]\d{6,9}$"#).flatMap(Int.init)
        let gpuValid = gpuLow != nil && gpuHigh != nil && gpuLow! <= gpuHigh!
        let board = BackendMetricParser.valid(fields["board"], #"^[a-zA-Z0-9._-]{1,24}$"#)
        let system = BackendMetricParser.valid(fields["fullname"], #"^(?:OpenHarmony|HarmonyOS)-\d{1,3}(?:\.\d{1,5}){1,4}$"#)
        let version = BackendMetricParser.valid(fields["daemonPerfVersion"], #"^\d{1,3}(?:\.\d{1,5}){1,3}$"#)
        let abi = BackendMetricParser.valid(fields["abilist"], #"^(?:arm64-v8a|armeabi-v7a|x86_64|riscv64)(?:, ?armeabi-v7a)?$"#)
        let summary: BackendMetrics.Hardware? = chip == nil && !validSize && clusters.isEmpty ? nil :
            .init(chip: chip, maxKHz: clusters.map(\.maxKHz).max(), width: validSize ? width : nil, height: validSize ? height : nil)
        let details: BackendMetrics.Performance? = clusters.isEmpty && !gpuValid && board == nil && system == nil && version == nil && abi == nil ? nil :
            .init(clusters: clusters, gpuMinHz: gpuValid ? gpuLow : nil, gpuMaxHz: gpuValid ? gpuHigh : nil,
                  board: board, system: system, version: version, abi: abi)
        return summary == nil && details == nil ? nil : .init(summary: summary, details: details)
    }
}

// The call site serialises requests on its connection queue. A new session
// invalidates cached hardware even if the USB serial string is unchanged.
final class BackendMetricsService {
    typealias Shell = (_ serial: String, _ command: String, _ timeout: TimeInterval) throws -> String
    enum MetricsError: Error { case unavailable }
    private var session: Int64?
    private var profile: BackendHardwareReport?

    init() {}

    func read(session: Int64, serial: String, developer: Bool, shell: Shell) throws -> BackendMetrics {
        if self.session != session {
            self.session = session
            profile = try? BackendHardwareReport.parse(shell(serial, "SP_daemon -deviceinfo", 4))
        }
        let result = try shell(serial, BackendMetrics.command(developer: developer), 6)
        guard let metrics = BackendMetrics.parse(result, developer: developer, profile: profile) else {
            throw MetricsError.unavailable
        }
        return metrics
    }

    func disconnect() {
        session = nil
        profile = nil
    }
}

private enum BackendMetricParser {
    struct Display { let text: String; let width: Int; let height: Int }

    static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern)
    }
    static func groups(_ text: String, _ pattern: String) -> [String]? {
        guard let expression = regex(pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return String(text[range])
        }
    }
    static func capture(_ text: String, _ pattern: String) -> String? { groups(text, pattern)?.first }
    static func matches(_ text: String, _ pattern: String) -> Bool {
        guard let expression = regex(pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return false }
        return match.range.location == 0 && match.range.length == (text as NSString).length
    }
    static func valid(_ text: String?, _ pattern: String) -> String? {
        guard let text, matches(text, pattern) else { return nil }
        return text
    }
    static func number(_ text: String, _ pattern: String, _ range: ClosedRange<Int>) -> Int? {
        guard let value = capture(text, pattern).flatMap(Int.init), range.contains(value) else { return nil }
        return value
    }
    static func positive(_ text: String, _ pattern: String) -> Int? {
        number(text, pattern, 1...Int.max)
    }
    static func sections(_ output: String) -> [String: String] {
        let marker = #"(?m)^SM_METRICS_([A-Z]+)\h*$"#
        guard let expression = regex(marker) else { return [:] }
        let matches = expression.matches(in: output, range: NSRange(output.startIndex..., in: output))
        var result: [String: String] = [:]
        for pair in zip(matches, matches.dropFirst()) {
            guard let keyRange = Range(pair.0.range(at: 1), in: output),
                  let start = Range(pair.0.range, in: output)?.upperBound,
                  let end = Range(pair.1.range, in: output)?.lowerBound else { continue }
            let key = String(output[keyRange])
            if key == "END" { break }
            result[key] = String(output[start..<end])
        }
        return result
    }
    private static func field(_ block: String, _ name: String) -> String? {
        capture(block, #"(?m)^\h*"# + NSRegularExpression.escapedPattern(for: name) + #"(?::|\h+)\h*([^\r\n]*?)\h*$"#)
    }
    private static func bounds(_ block: String) -> (Int, Int)? {
        guard let dimensions = groups(block, #"(?m)^\h*Bounds<L,T,W,H>:\h*0,\h*0,\h*(\d{1,5}),\h*(\d{1,5}),?\h*$"#),
              dimensions.count == 2, let width = Int(dimensions[0]), let height = Int(dimensions[1]),
              (240...10_000).contains(width), (240...10_000).contains(height) else { return nil }
        return (width, height)
    }
    static func currentDisplay(_ dump: String) -> Display? {
        let heading = #"(?m)^-+\h*Screen ID:\h*(\d+)\h*-+\h*$"#
        guard let expression = regex(heading) else { return nil }
        let headings = expression.matches(in: dump, range: NSRange(dump.startIndex..., in: dump))
        if headings.isEmpty {
            let candidates = regex(#"(?m)^\h*Bounds<L,T,W,H>:\h*0,\h*0,\h*\d{1,5},\h*\d{1,5},?\h*$"#)?
                .matches(in: dump, range: NSRange(dump.startIndex..., in: dump)) ?? []
            let sizes = candidates.compactMap { Range($0.range, in: dump).flatMap { bounds(String(dump[$0])) } }
            guard let first = sizes.first, sizes.allSatisfy({ $0.0 == first.0 && $0.1 == first.1 }) else { return nil }
            return .init(text: dump, width: first.0, height: first.1)
        }
        var selected: Display?
        var best = -1
        var ambiguous = false
        for (index, match) in headings.enumerated() {
            guard let idRange = Range(match.range(at: 1), in: dump),
                  let start = Range(match.range, in: dump)?.upperBound else { continue }
            let end = index + 1 < headings.count ? Range(headings[index + 1].range, in: dump)?.lowerBound ?? dump.endIndex : dump.endIndex
            let block = String(dump[start..<end])
            if field(block, "ScreenType") == "2" || field(block, "SourceMode") == "1" || field(block, "RSScreenId") == "4294967295" { continue }
            guard let size = bounds(block) else { continue }
            let id = String(dump[idRange]); let displayID = field(block, "DisplayId")
            var score = 0
            if field(block, "ScreenType") == "1" { score += 2 }
            if field(block, "SourceMode") == "0" { score += 2 }
            if field(block, "ScreenPowerState") == "0" { score += 2 }
            if displayID == id { score += 1 }
            if displayID != nil && displayID == field(block, "MainDisplayIdOfGroup") { score += 3 }
            if selected == nil || score > best {
                selected = .init(text: block, width: size.0, height: size.1)
                best = score
                ambiguous = false
            } else if score == best, let selected, selected.width != size.0 || selected.height != size.1 { ambiguous = true }
        }
        return ambiguous ? nil : selected
    }
    static func fold(_ display: String) -> String? {
        guard let raw = capture(display, #"(?m)^\h*DisplayFoldStatus:\h*(?:FOLD_STATUS_)?([A-Z_0-9]{1,48})\h*$"#) else { return nil }
        let value = raw.replacingOccurrences(of: "EXPANDED", with: "EXPAND").replacingOccurrences(of: "FOLDED", with: "FOLD")
        let status = ["1": "EXPAND", "2": "FOLD", "3": "HALF_FOLD", "11": "EXPAND_BOTH", "12": "FOLD_EXPAND",
                      "13": "HALF_EXPAND", "21": "EXPAND_HALF", "22": "FOLD_HALF", "23": "HALF_BOTH",
                      "EXPAND": "EXPAND", "FOLD": "FOLD", "HALF_FOLD": "HALF_FOLD",
                      "EXPAND_WITH_SECOND_EXPAND": "EXPAND_BOTH", "FOLD_WITH_SECOND_EXPAND": "FOLD_EXPAND",
                      "HALF_FOLD_WITH_SECOND_EXPAND": "HALF_EXPAND", "EXPAND_WITH_SECOND_HALF_FOLD": "EXPAND_HALF",
                      "FOLD_WITH_SECOND_HALF_FOLD": "FOLD_HALF", "HALF_FOLD_WITH_SECOND_HALF_FOLD": "HALF_BOTH"]
        return status[value]
    }
    static func uptime(_ output: String) -> Int? {
        guard let expression = regex(#"(?m)^up (?:(\d{1,4}) weeks?, )?(?:(\d{1,2}) days?, )?(?:(\d{1,2}) hours?, )?(\d{1,2}) minutes?\h*$"#),
              let match = expression.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)) else { return nil }
        let scales = [10_080, 1_440, 60, 1]
        return (1...4).reduce(0) { result, index in
            guard let range = Range(match.range(at: index), in: output), let value = Int(output[range]) else { return result }
            return result + value * scales[index - 1]
        }
    }
    static func diagnostics(_ sections: [String: String], battery: String, memory: String, display: String,
                            performance: BackendMetrics.Performance?) -> BackendMetrics.Diagnostics? {
        func section(_ name: String) -> String { sections[name] ?? "" }
        let arch = capture(section("ARCH"), #"(?m)^(aarch64|arm64|armv7l|riscv64|x86_64)\h*$"#)
        let kernel = capture(section("KERNEL"), #"(?m)^(HongMeng Kernel [0-9]+(?:\.[0-9]+){1,3})\h*$"#)
        let api = number(section("API"), #"(?m)^(\d{1,3})\h*$"#, 1...200)
        let hardware = capture(section("HW"), #"(?m)^([A-Z0-9][A-Z0-9._-]{1,18})\h*$"#)
        let abi = capture(section("ABI"), #"(?m)^((?:arm64-v8a|armeabi-v7a|x86_64|riscv64)(?:, ?armeabi-v7a)?)\h*$"#) ?? performance?.abi
        let cores = number(section("CPU"), #"(?m)^(\d{1,3})\h*$"#, 1...256)
        let patch = capture(section("PATCH"), #"(?m)^(20\d\d[-/]\d\d[-/]\d\d)\h*$"#)
        let hdc = capture(section("HDC"), #"(?m)^(?:Ver: *)?(\d+(?:\.\d+){1,3}[a-z]?)\h*$"#)
        let health = number(battery, #"(?m)^\h*healthState:\h*(\d)\h*$"#, 1...5)
        let technology = capture(battery, #"(?im)^\h*technology:\h*(Li-poly|Li-ion|LiPo|Li-ion-polymer)\h*$"#)
        let voltage = number(battery, #"(?m)^\h*voltage:\h*(\d{7,8})\h*$"#, 1_000_000...12_000_000)
        func dimension(_ name: String) -> Int? {
            number(display, #"(?m)^\h*"# + name + #":\h*(\d{1,5})\h*$"#, 1...10_000)
        }
        let virtualWidth = dimension("VirtualWidth"), virtualHeight = dimension("VirtualHeight")
        let physicalWidth = dimension("PhyWidth"), physicalHeight = dimension("PhyHeight")
        var swapTotal = positive(memory, #"(?m)^SwapTotal:\h*(\d{1,12})\h+kB\h*$"#)
        var swapFree = number(memory, #"(?m)^SwapFree:\h*(\d{1,12})\h+kB\h*$"#, 0...Int.max)
        if swapTotal == nil || swapFree == nil || swapFree! > swapTotal! { swapTotal = nil; swapFree = nil }
        if arch == nil, kernel == nil, api == nil, hardware == nil, abi == nil, cores == nil, patch == nil,
           hdc == nil, health == nil, technology == nil, voltage == nil, virtualWidth == nil,
           physicalWidth == nil, swapTotal == nil, performance == nil { return nil }
        return .init(architecture: arch, kernel: kernel, apiVersion: api, hardware: hardware, abi: abi,
                     processors: cores, securityPatch: patch, hdcVersion: hdc, health: health,
                     technology: technology, microvolts: voltage, virtualWidth: virtualWidth,
                     virtualHeight: virtualHeight, physicalWidth: physicalWidth, physicalHeight: physicalHeight,
                     swapTotalKiB: swapTotal, swapFreeKiB: swapFree, performance: performance)
    }
}
