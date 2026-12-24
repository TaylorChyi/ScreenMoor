package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import org.junit.jupiter.api.Test;
import java.nio.file.Path;
import static org.junit.jupiter.api.Assertions.*;

class DeviceMetricsTest {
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
        assertEquals("Kirin 9020", DeviceMetrics.readChip(hdc, "TEST_PHONE_A"));
        assertEquals("Kirin 9020A", DeviceMetrics.readChip(hdc, "TEST_PHONE_B"));
        assertNull(DeviceMetrics.readChip(hdc, "TEST_PHONE_C"));
        assertNull(DeviceMetrics.readChip(hdc, "TEST_PHONE_D"));
        assertNull(DeviceMetrics.readChip(hdc, "TEST_PHONE_E"));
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
            DisplayFoldStatus: EXPAND
            RefreshRate: 90
            Bounds<L,T,W,H>: 0, 0, 2240, 1344,
            RefreshRate: 120
            Bounds<L,T,W,H>: 0, 0, 980, 980,
            PhyWidth: 85
            PhyHeight: 140
            VirtualWidth: 448
            VirtualHeight: 747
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
        var metrics = DeviceMetrics.read(hdc,"PHONE_TEST_123",true);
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
        assertEquals(1344,metrics.width());
        assertEquals(2240,metrics.height());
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

    @Test void rejectsMalformedValuesWithoutDiscardingOtherSections() {
        String malformed = SAMPLE.replace("capacity: 74", "capacity: 999")
                .replace("502000000 122000000 370000000", "502000000 800000000 370000000")
                .replace("MemAvailable: 3400000 kB", "MemAvailable: 14000000 kB")
                .replace("Bounds<L,T,W,H>: 0, 0, 2240, 1344,", "Bounds<L,T,W,H>: 1, 0, 2240, 1344,")
                .replace("aarch64", "secret serial ABC123")
                .replace("27\nSM_METRICS_END", "[Fail] command error\nSM_METRICS_END");
        var metrics = DeviceMetrics.parse(malformed,true);
        assertNotNull(metrics);
        assertNull(metrics.batteryPercent());
        assertEquals(1,metrics.chargingStatus());
        assertNull(metrics.storageTotalKiB());
        assertNull(metrics.memoryTotalKiB());
        assertEquals(980,metrics.width());
        assertNull(metrics.diagnostics().architecture());
        assertNull(metrics.diagnostics().apiVersion());
        assertFalse(DesktopBridge.JSON.writeValueAsString(metrics).contains("secret"));
        assertNull(DeviceMetrics.parse("SM_METRICS_BATTERY\n[Fail] disconnected\nSM_METRICS_END",false));
    }

    @Test void normalModeDoesNotRequestOrPublishDiagnostics() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                assertFalse(command.contains("uname"));
                assertFalse(command.contains("const.hdc.version"));
                return SAMPLE;
            }
        };
        var normal = DeviceMetrics.read(hdc,"PHONE_TEST_123",false);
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
                .replace("chargingStatus: 1", "chargingStatus: 4"),true);
        assertEquals(0,metrics.storageFreeKiB());
        assertEquals(0,metrics.memoryAvailableKiB());
        assertNull(metrics.chargingStatus());
    }
}
