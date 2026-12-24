package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import org.junit.jupiter.api.Test;
import java.nio.file.Path;
import static org.junit.jupiter.api.Assertions.*;

class AutoConnectTest {
    private static HdcClient target(String brand, String type) {
        return new HdcClient(Path.of("unused")) {
            @Override public String getParam(String serial, String name) {
                return switch (name) {
                    case "const.product.brand" -> brand;
                    case "const.product.devicetype" -> type;
                    default -> throw new AssertionError("Model names must not be part of auto-connect eligibility");
                };
            }
        };
    }

    @Test void phoneEligibilityIsIndependentOfModelOrProductFamily() {
        assertTrue(AutoConnect.supported(target("HUAWEI", "phone"), "PHONE_TEST_01"));
        assertTrue(AutoConnect.supported(target("Huawei ", "PHONE"), "PHONE_TEST_02"));
        assertFalse(AutoConnect.supported(target("HUAWEI", "tablet"), "TABLET_TEST_01"));
        assertFalse(AutoConnect.supported(target("OTHER", "phone"), "PHONE_TEST_03"));
        assertFalse(AutoConnect.supported(target("HUAWEI", "phone"), "127.0.0.1:1234"));
    }

    @Test void oneRoundTripReadsModelAndEligibilityTogether() {
        int[] calls = {0};
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                calls[0]++;
                return "SM1\n Huawei \nphone \n\nDEVICE MODEL 01\nSystem version\nSM2";
            }
        };
        var found = AutoConnect.identify(hdc,"TEST_PHONE_123");
        assertEquals(1,calls[0]);
        assertTrue(found.supported());
        assertEquals("DEVICE MODEL 01",found.device().model());
        assertEquals("System version",found.device().osVersion());
        assertEquals("Huawei",found.brand());
        assertEquals("DEVICE MODEL 01",found.modelNumber());
    }

    @Test void overviewKeepsTheModelNumberSeparateAndOmitsPrivateIdentifiers() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                return "SM1\nHUAWEI\nphone\nDemo phone\nDEMO-01\nnull\nSM2";
            }
        };
        var phone = AutoConnect.identify(hdc,"TEST_PHONE_123");
        var details = DesktopBridge.Details.from(phone, "Kirin 9020");
        assertEquals("Kirin 9020", details.chip());
        assertEquals("Demo phone",phone.device().model());
        assertEquals("DEMO-01",details.modelNumber());
        assertEquals("HarmonyOS",details.system());
        assertEquals("",details.osVersion());
        assertFalse(DesktopBridge.JSON.writeValueAsString(details).contains("TEST_PHONE_123"));
    }

    @Test void incompleteBatchCannotBypassPhoneCheck() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                return "SM1\nHUAWEI\nphone\ninterrupted";
            }
            @Override public String getParam(String serial, String name) { return "unknown"; }
        };
        assertFalse(AutoConnect.identify(hdc,"TEST_PHONE_123").supported());
    }
}
