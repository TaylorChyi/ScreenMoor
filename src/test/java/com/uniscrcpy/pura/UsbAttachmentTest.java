package com.uniscrcpy.pura;

import org.junit.jupiter.api.Test;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.jupiter.api.Assertions.*;

class UsbAttachmentTest {
    private static String device(String session) {
        return "+-o \"HDC Device\"@01100000 <class IOUSBHostDevice, id 0xabc, registered>\n"
                + "  \"USB Product Name\" = \"\"HDC Device\"\"\n"
                + "  \"idVendor\" = 4817\n  \"sessionID\" = " + session + "\n";
    }

    @Test void sameSerialNewPhysicalSessionIsAChange() {
        var sample = new AtomicReference<>(device("101"));
        var tracker = new UsbAttachment(sample::get);
        assertTrue(tracker.changed(List.of("USBPHONE")));
        assertFalse(tracker.changed(List.of("USBPHONE")));
        sample.set(device("102"));
        assertTrue(tracker.changed(List.of("USBPHONE")));
        assertEquals(List.of("USBPHONE"), tracker.current());
        assertFalse(tracker.changed(List.of("USBPHONE")));
    }

    @Test void oneHdcEmptySampleIsDebouncedOnlyWhileSamePhysicalDeviceRemains() {
        var sample = new AtomicReference<>(device("101"));
        var tracker = new UsbAttachment(sample::get);
        tracker.changed(List.of("USBPHONE"));
        assertFalse(tracker.changed(List.of()));
        assertEquals(List.of("USBPHONE"), tracker.current());
        assertTrue(tracker.changed(List.of()));
        assertTrue(tracker.current().isEmpty());
        assertTrue(tracker.changed(List.of("USBPHONE")));
        sample.set("");
        assertTrue(tracker.changed(List.of("USBPHONE")));
        assertTrue(tracker.current().isEmpty());
    }

    @Test void noEmptyHdcSampleNeededToDetectFastReplug() {
        var sample = new AtomicReference<>(device("101"));
        var tracker = new UsbAttachment(sample::get);
        tracker.changed(List.of("USBPHONE"));
        sample.set(device("202"));
        assertTrue(tracker.changed(List.of("USBPHONE")));
    }

    @Test void ignoresOtherVendorsAndDoesNotExposeRawIdentifiers() {
        var other = device("12345").replace("4817", "1111");
        assertTrue(UsbAttachment.physicalTokens(other).isEmpty());
        var tokens = UsbAttachment.physicalTokens(device("12345"));
        assertEquals(1, tokens.size());
        assertFalse(tokens.getFirst().contains("12345"));
        assertEquals(32, tokens.getFirst().length());
    }

    @Test void failedIoregSampleDoesNotInventPhysicalChange() {
        var sample = new AtomicReference<>(device("101"));
        var tracker = new UsbAttachment(sample::get);
        tracker.changed(List.of("USBPHONE"));
        sample.set(null);
        assertFalse(tracker.changed(List.of("USBPHONE")));
    }
}
