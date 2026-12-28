import Foundation

#if !BACKEND_SUITE
@main
#endif
enum BackendMetricsTest {
    private static let profile = """
        sn: PRIVATE_SERIAL
        deviceTypeName: kirin9020
        activeMode: 980x980
        board: hw
        fullname: OpenHarmony-7.0.0.130
        daemonPerfVersion: 1.1.0
        abilist: arm64-v8a
        cpu_c1_cluster: 0 1 2 3
        cpu_c1_min: 418000
        cpu_c1_max: 1600000
        cpu_c2_cluster: 4 5 6 7 8 9
        cpu_c2_min: 418000
        cpu_c2_max: 2151000
        cpu_c3_cluster: 10 11
        cpu_c3_min: 1210000
        cpu_c3_max: 2500000
        cpu_cluster_name: policy0 policy1 policy2
        gpu_min_freq: 239000000
        gpu_max_freq: 840000000
        """

    private static let snapshot = """
        SM_METRICS_BATTERY
        capacity: 74
        chargingStatus: 1
        temperature: 321
        healthState: 1
        technology: Li-poly
        voltage: 4030000
        SM_METRICS_STORAGE
        1K-blocks Used Available
        502000000 122000000 370000000
        SM_METRICS_MEMORY
        MemTotal: 12600000 kB
        MemAvailable: 3400000 kB
        SwapTotal: 4000000 kB
        SwapFree: 3500000 kB
        SM_METRICS_DISPLAY
        ---------------- Screen ID: 0 ----------------
        DisplayFoldStatus: EXPAND
        DisplayId: 0
        RSScreenId: 0
        SourceMode: 0
        ScreenPowerState: 0
        ScreenType: 1
        RefreshRate: 90
        Bounds<L,T,W,H>: 0, 0, 2240, 1344,
        PhyWidth: 85
        PhyHeight: 140
        VirtualWidth: 448
        VirtualHeight: 747
        MainDisplayIdOfGroup 0
        ---------------- Screen ID: 1017 ----------------
        DisplayId: 1017
        RSScreenId: 4294967295
        SourceMode: 1
        ScreenPowerState: 10
        ScreenType: 2
        RefreshRate: 120
        Bounds<L,T,W,H>: 0, 0, 980, 980,
        SM_METRICS_OS
        6.0.1
        SM_METRICS_UPTIME
        up 0 weeks, 1 day, 2 hours, 3 minutes
        SM_METRICS_ARCH
        aarch64
        SM_METRICS_KERNEL
        HongMeng Kernel 1.14.2
        SM_METRICS_API
        27
        SM_METRICS_HW
        DEMO-HW
        SM_METRICS_ABI
        arm64-v8a
        SM_METRICS_CPU
        12
        SM_METRICS_PATCH
        2025/11/01
        SM_METRICS_HDC
        Ver: 3.1.2a
        SM_METRICS_END
        """

    static func main() throws {
        try basicAndCache()
        try partialAndPrivacy()
        print("BackendMetricsTest passed")
    }

    private static func basicAndCache() throws {
        let service = BackendMetricsService()
        var hardwareCalls = 0
        var dynamicCalls = 0
        let shell: BackendMetricsService.Shell = { serial, command, timeout in
            precondition(serial == "TEST_PHONE")
            if command == "SP_daemon -deviceinfo" {
                precondition(timeout == 4)
                hardwareCalls += 1
                return profile
            }
            precondition(timeout == 6)
            dynamicCalls += 1
            precondition(command.contains("hidumper -s BatteryService"))
            precondition(!command.contains("TEST_PHONE"))
            if dynamicCalls == 2 { precondition(command.contains("uname -m")) }
            else { precondition(!command.contains("uname")) }
            return snapshot
        }
        let normal = try service.read(session: 1, serial: "TEST_PHONE", developer: false, shell: shell)
        precondition(normal.batteryPercent == 74 && normal.temperatureTenths == 321)
        precondition(normal.storageTotalKiB == 502_000_000 && normal.memoryAvailableKiB == 3_400_000)
        precondition(normal.width == 2240 && normal.height == 1344 && normal.refreshRate == 90)
        precondition(normal.foldStatus == "EXPAND" && normal.systemVersion == "6.0.1" && normal.uptimeMinutes == 1563)
        precondition(normal.hardware?.chip == "Kirin 9020" && normal.hardware?.maxKHz == 2_500_000)
        precondition(normal.diagnostics == nil)
        let normalJSON = String(decoding: try JSONEncoder().encode(normal), as: UTF8.self)
        precondition(!normalJSON.contains("policy0") && !normalJSON.contains("PRIVATE_SERIAL") && !normalJSON.contains("TEST_PHONE"))

        let developer = try service.read(session: 1, serial: "TEST_PHONE", developer: true, shell: shell)
        precondition(hardwareCalls == 1 && dynamicCalls == 2)
        precondition(developer.diagnostics?.architecture == "aarch64")
        precondition(developer.diagnostics?.kernel == "HongMeng Kernel 1.14.2")
        precondition(developer.diagnostics?.apiVersion == 27 && developer.diagnostics?.processors == 12)
        precondition(developer.diagnostics?.physicalHeight == 140 && developer.diagnostics?.swapFreeKiB == 3_500_000)
        precondition(developer.diagnostics?.performance?.clusters.count == 3)
        precondition(developer.diagnostics?.performance?.clusters[1].policy == "policy1")
        precondition(developer.diagnostics?.performance?.gpuMaxHz == 840_000_000)
        precondition(developer.diagnostics?.performance?.board == "hw")
        let developerJSON = String(decoding: try JSONEncoder().encode(developer), as: UTF8.self)
        precondition(!developerJSON.contains("PRIVATE_SERIAL") && !developerJSON.contains("TEST_PHONE"))
        _ = try service.read(session: 2, serial: "TEST_PHONE", developer: false, shell: shell)
        precondition(hardwareCalls == 2)
        service.disconnect()
        _ = try service.read(session: 2, serial: "TEST_PHONE", developer: false, shell: shell)
        precondition(hardwareCalls == 3)
    }

    private static func partialAndPrivacy() throws {
        let contaminated = profile.replacingOccurrences(of: "10 11", with: "3 11")
            .replacingOccurrences(of: "2151000", with: "99999")
            .replacingOccurrences(of: "840000000", with: "100000000")
            .replacingOccurrences(of: "980x980", with: "0x980")
        let hardware = BackendHardwareReport.parse(contaminated)
        precondition(hardware?.summary?.maxKHz == 1_600_000 && hardware?.summary?.width == nil)
        precondition(hardware?.details?.clusters.count == 1 && hardware?.details?.gpuMaxHz == nil)
        precondition(BackendHardwareReport.parse("sn: PRIVATE_SERIAL\n[Fail] unsupported") == nil)
        precondition(BackendHardwareReport.parse("deviceTypeName: kirin9020 SERIAL") == nil)

        let malformed = snapshot.replacingOccurrences(of: "capacity: 74", with: "capacity: 999")
            .replacingOccurrences(of: "502000000 122000000 370000000", with: "502000000 800000000 370000000")
            .replacingOccurrences(of: "MemAvailable: 3400000 kB", with: "MemAvailable: 14000000 kB")
            .replacingOccurrences(of: "Bounds<L,T,W,H>: 0, 0, 2240, 1344,", with: "Bounds<L,T,W,H>: 1, 0, 2240, 1344,")
            .replacingOccurrences(of: "aarch64", with: "secret serial ABC123")
            .replacingOccurrences(of: "27\nSM_METRICS_HW", with: "[Fail] command error\nSM_METRICS_HW")
        let metrics = try XCTUnwrap(BackendMetrics.parse(malformed, developer: true))
        precondition(metrics.batteryPercent == nil && metrics.chargingStatus == 1)
        precondition(metrics.storageTotalKiB == nil && metrics.memoryTotalKiB == nil && metrics.width == nil)
        precondition(metrics.diagnostics?.architecture == nil && metrics.diagnostics?.apiVersion == nil)
        let redacted = String(decoding: try JSONEncoder().encode(metrics), as: UTF8.self)
        precondition(!redacted.contains("secret"))
        precondition(BackendMetrics.parse("SM_METRICS_BATTERY\n[Fail] disconnected\nSM_METRICS_END", developer: false) == nil)

        let full = snapshot.replacingOccurrences(of: "502000000 122000000 370000000", with: "502000000 502000000 0")
            .replacingOccurrences(of: "MemAvailable: 3400000 kB", with: "MemAvailable: 0 kB")
            .replacingOccurrences(of: "chargingStatus: 1", with: "chargingStatus: 4")
        let zero = try XCTUnwrap(BackendMetrics.parse(full, developer: true))
        precondition(zero.storageFreeKiB == 0 && zero.memoryAvailableKiB == 0 && zero.chargingStatus == nil)
        precondition(BackendMetrics.isQuery("metrics") && BackendMetrics.isQuery("developer-metrics") && !BackendMetrics.isQuery("gallery"))
    }

    private static func XCTUnwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw BackendMetricsService.MetricsError.unavailable }
        return value
    }
}
