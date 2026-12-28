package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import org.junit.jupiter.api.Test;
import java.nio.file.Path;
import static org.junit.jupiter.api.Assertions.*;

class DeviceMetricsTest {
    private static final String PROFILE = """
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
            """;

    @Test void readsHardwareOncePerConnectionAndLimitsDiagnosticsToDeveloperMode() {
        var calls = new int[1];
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                if (!command.equals("SP_daemon -deviceinfo")) return SAMPLE;
                calls[0]++;
                return serial.equals("first") ? PROFILE : "deviceTypeName: kirin9000s";
            }
        };
        var bridge = new DesktopBridge();
        var normal = bridge.metrics(new DesktopBridge.Request(1,"metrics",1,null,null,null,null), hdc, "first");
        assertEquals("Kirin 9020", normal.hardware().chip());
        assertEquals(2500000, normal.hardware().maxKHz());
        assertEquals(980, normal.hardware().width());
        assertEquals(2240, normal.width());
        assertEquals(1344, normal.height());
        assertNull(normal.diagnostics());
        assertFalse(DesktopBridge.JSON.writeValueAsString(normal).contains("policy0"));
        var dev = bridge.metrics(new DesktopBridge.Request(2,"developer-metrics",1,null,null,null,null), hdc, "first");
        var info = dev.diagnostics().performance();
        assertEquals(1, calls[0]);
        assertEquals(3, info.clusters().size());
        assertEquals("policy1", info.clusters().get(1).policy());
        assertEquals(6, info.clusters().get(1).cpus().size());
        assertEquals(2151000, info.clusters().get(1).maxKHz());
        assertEquals(239000000L, info.gpuMinHz());
        assertEquals(840000000L, info.gpuMaxHz());
        assertEquals("OpenHarmony-7.0.0.130", info.system());
        assertEquals("1.1.0", info.version());
        assertEquals("hw", info.board());
        assertFalse(DesktopBridge.JSON.writeValueAsString(dev).contains("PRIVATE_SERIAL"));
        var next = bridge.metrics(new DesktopBridge.Request(3,"metrics",2,null,null,null,null), hdc, "second");
        assertEquals(2, calls[0]);
        assertEquals("Kirin 9000S", next.hardware().chip());
        assertNull(next.hardware().maxKHz());
    }

    @Test void invalidRangesAndOverlappingCpuIdsDoNotPolluteOtherReadings() {
        var report = SmartPerf.parse(PROFILE.replace("10 11", "3 11").replace("2151000", "99999")
                .replace("840000000", "100000000").replace("980x980", "0x980"));
        assertEquals(1600000, report.summary().maxKHz());
        assertNull(report.summary().width());
        assertNull(report.details().gpuMaxHz());
        assertEquals(1, report.details().clusters().size());
        assertNull(SmartPerf.parse("sn: PRIVATE_SERIAL\n[Fail] unsupported"));
    }

    @Test void acceptsOnlyExplicitSmartPerfChipNames() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                assertEquals("SP_daemon -deviceinfo", command);
                assertEquals(4, timeout);
                return switch (serial) {
                    case "TEST_PHONE_A" -> "sn: TEST_PHONE_A\r\ndeviceTypeName: kirin9020\r\nmodel: DEMO";
                    case "TEST_PHONE_B" -> "  deviceTypeName: Kirin 9020a ";
                    case "TEST_PHONE_C" -> "deviceTypeName: unknown\nname: kirin9020\ncpu_c3_max: 2500000";
                    case "TEST_PHONE_D" -> "deviceTypeName: kirin9020 TEST_PHONE_D";
                    default -> "";
                };
            }
        };
        assertEquals("Kirin 9020", SmartPerf.read(hdc, "TEST_PHONE_A").summary().chip());
        assertEquals("Kirin 9020A", SmartPerf.read(hdc, "TEST_PHONE_B").summary().chip());
        assertNull(SmartPerf.read(hdc, "TEST_PHONE_C"));
        assertNull(SmartPerf.read(hdc, "TEST_PHONE_D"));
        assertNull(SmartPerf.read(hdc, "TEST_PHONE_E"));
    }

    private static final String SAMPLE = """
            SM_METRICS_BATTERY
            capacity: 74
            batteryLevel: 1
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
            [old event] Default screen id : 1017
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
            SM_METRICS_ARCH
            aarch64
            SM_METRICS_KERNEL
            HongMeng Kernel 1.14.2
            SM_METRICS_API
            27
            SM_METRICS_END
            """;

    @Test void readsOneBoundedFixedCommandAndIgnoresPrivateOrNoisyFields() {
        int[] calls = {0};
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                calls[0]++;
                assertEquals("PHONE_TEST_123", serial);
                assertEquals(6, timeout);
                assertTrue(command.contains("hidumper -s BatteryService -a '-i'"));
                assertTrue(command.contains("hidumper -s DisplayManagerService -a '-a'"));
                assertFalse(command.contains("PHONE_TEST_123"));
                return SAMPLE;
            }
        };
        var metrics = DeviceMetrics.read(hdc,"PHONE_TEST_123",true,null);
        assertEquals(1,calls[0]);
        assertNotNull(metrics);
        assertEquals(74, metrics.batteryPercent());
        assertEquals(1, metrics.chargingStatus());
        assertEquals(321, metrics.temperatureTenths());
        assertEquals(502000000,metrics.storageTotalKiB());
        assertEquals(122000000,metrics.storageUsedKiB());
        assertEquals(370000000,metrics.storageFreeKiB());
        assertEquals(12600000,metrics.memoryTotalKiB());
        assertEquals(3400000,metrics.memoryAvailableKiB());
        assertEquals(2240,metrics.width());
        assertEquals(1344,metrics.height());
        assertEquals(90,metrics.refreshRate());
        assertEquals("EXPAND",metrics.foldStatus());
        assertEquals("aarch64",metrics.diagnostics().architecture());
        assertEquals("HongMeng Kernel 1.14.2",metrics.diagnostics().kernel());
        assertEquals(27,metrics.diagnostics().apiVersion());
        assertEquals(1563,metrics.uptimeMinutes());
        assertEquals("6.0.1",metrics.systemVersion());
        var extra = metrics.diagnostics();
        assertEquals(12,extra.processors());
        assertEquals("DEMO-HW",extra.hardware());
        assertEquals("arm64-v8a",extra.abi());
        assertEquals("2025/11/01",extra.securityPatch());
        assertEquals("3.1.2a",extra.hdcVersion());
        assertEquals(4030000,extra.microvolts());
        assertEquals(448,extra.virtualWidth());
        assertEquals(140,extra.physicalHeight());
        assertEquals(3500000L,extra.swapFreeKiB());
        assertFalse(DesktopBridge.JSON.writeValueAsString(metrics).contains("PHONE_TEST_123"));
    }

    @Test void hingeStatusDoesNotSelectScreenSizeOrOrientation() {
        String[] codes = {"1", "2", "3", "11", "12", "13", "21", "22", "23",
                "FOLD_STATUS_EXPANDED_WITH_SECOND_EXPANDED", "HALF_FOLD_WITH_SECOND_EXPAND", "UNKNOWN", "0"};
        String[] labels = {"EXPAND", "FOLD", "HALF_FOLD", "EXPAND_BOTH", "FOLD_EXPAND", "HALF_EXPAND",
                "EXPAND_HALF", "FOLD_HALF", "HALF_BOTH", "EXPAND_BOTH", "HALF_EXPAND", null, null};
        for (int i = 0; i < codes.length; i++) {
            var metrics = DeviceMetrics.parse(SAMPLE.replace("EXPAND", codes[i]), false, null);
            assertEquals(labels[i], metrics.foldStatus(), codes[i]);
            assertEquals(2240, metrics.width());
            assertEquals(1344, metrics.height());
        }
    }

    @Test void rejectsMalformedValuesWithoutDiscardingOtherSections() {
        String malformed = SAMPLE.replace("capacity: 74", "capacity: 999")
                .replace("502000000 122000000 370000000", "502000000 800000000 370000000")
                .replace("MemAvailable: 3400000 kB", "MemAvailable: 14000000 kB")
                .replace("Bounds<L,T,W,H>: 0, 0, 2240, 1344,", "Bounds<L,T,W,H>: 1, 0, 2240, 1344,")
                .replace("aarch64", "secret serial ABC123")
                .replace("27\nSM_METRICS_END", "[Fail] command error\nSM_METRICS_END");
        var metrics = DeviceMetrics.parse(malformed,true,null);
        assertNotNull(metrics);
        assertNull(metrics.batteryPercent());
        assertEquals(1,metrics.chargingStatus());
        assertNull(metrics.storageTotalKiB());
        assertNull(metrics.memoryTotalKiB());
        assertNull(metrics.width());
        assertNull(metrics.diagnostics().architecture());
        assertNull(metrics.diagnostics().apiVersion());
        assertFalse(DesktopBridge.JSON.writeValueAsString(metrics).contains("secret"));
        assertNull(DeviceMetrics.parse("SM_METRICS_BATTERY\n[Fail] disconnected\nSM_METRICS_END",false,null));
    }

    @Test void normalModeDoesNotRequestOrPublishDiagnostics() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                assertFalse(command.contains("uname"));
                assertFalse(command.contains("const.hdc.version"));
                return SAMPLE;
            }
        };
        var normal = DeviceMetrics.read(hdc,"PHONE_TEST_123",false,null);
        assertEquals(74,normal.batteryPercent());
        assertNull(normal.diagnostics());
        assertFalse(DesktopBridge.JSON.writeValueAsString(normal).contains("DEMO-HW"));
        assertTrue(DeviceMetrics.isQuery("metrics"));
        assertTrue(DeviceMetrics.isQuery("developer-metrics"));
        assertFalse(DeviceMetrics.isQuery("gallery"));
    }

    @Test void fullStorageAndZeroAvailableMemoryRemainValid() {
        var metrics = DeviceMetrics.parse(SAMPLE.replace("502000000 122000000 370000000", "502000000 502000000 0")
                .replace("MemAvailable: 3400000 kB", "MemAvailable: 0 kB")
                .replace("chargingStatus: 1", "chargingStatus: 4"),true,null);
        assertEquals(0,metrics.storageFreeKiB());
        assertEquals(0,metrics.memoryAvailableKiB());
        assertNull(metrics.chargingStatus());
    }
}
