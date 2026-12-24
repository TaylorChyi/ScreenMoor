package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import org.junit.jupiter.api.Test;
import java.nio.file.Path;
import static org.junit.jupiter.api.Assertions.*;

class AutoConnectTest {
    @Test void distinguishesProtectionFromLockAndMissingFocus() {
        String row = " 0 1234 395 1 1 0 102 0\nFocus window: 395\nAll Focus window: ";
        assertEquals(AutoConnect.Focus.PROTECTED, AutoConnect.classify("wechat0" + row));
        assertEquals(AutoConnect.Focus.LOCKED, AutoConnect.classify("SCBScreenLock14" + row));
        assertEquals(AutoConnect.Focus.UNKNOWN, AutoConnect.classify("Focus window: 395"));
        assertEquals(AutoConnect.Focus.READY, AutoConnect.classify("Launcher" + row));
    }

    @Test void anyFocusedWindowCanBeProtected() {
        String[] detail = {"WinId: 42\r\nisPrivacyMode: true\r\n"};
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                if (command.endsWith("'-a'")) return "OtherApp 0 123 42 1 1 0 102\nFocus window: 42";
                assertEquals("hidumper -s WindowManagerService -a '-w 42'", command);
                return detail[0];
            }
        };
        assertEquals(AutoConnect.Focus.PROTECTED, AutoConnect.focus(hdc, "test"));
        detail[0] = "WinId: 42\nisPrivacyMode: false";
        assertEquals(AutoConnect.Focus.READY, AutoConnect.focus(hdc, "test"));
        for (String invalid : new String[]{"WinId: 43\nisPrivacyMode: true", "WinId: 42", "",
                "WinId: 42\nisPrivacyMode: false\nisPrivacyMode: true"}) {
            detail[0] = invalid;
            assertEquals(AutoConnect.Focus.UNKNOWN, AutoConnect.focus(hdc, "test"));
        }
    }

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
        var details = DesktopBridge.Details.from(phone);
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
