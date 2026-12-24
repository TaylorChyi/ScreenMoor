package com.uniscrcpy.pura;

import org.junit.jupiter.api.Test;
import java.time.*;
import static org.junit.jupiter.api.Assertions.*;

class ConnectionReportTest {
    @Test void newAttachmentDoesNotReportOldMirrorOrOldSync() {
        var r = new ConnectionReport(Clock.fixed(Instant.parse("2026-12-23T12:05:45Z"), ZoneOffset.ofHours(8)));
        r.attachment(true);
        assertEquals("20:05:45",r.displayTime());
        r.mirror(true);
        r.frame();
        r.scan("connection");
        r.finished(true);
        var old = r.snapshot(42);
        assertEquals(42L,old.get("decodedFrames"));
        assertTrue(old.containsKey("firstFrameAt"));
        assertTrue(old.containsKey("connectionScanFinishedAt"));
        r.scan("timer");
        assertTrue(r.snapshot(42).containsKey("connectionScanFinishedAt"));
        assertFalse(r.snapshot(42).containsKey("syncFinishedAt"));
        r.attachment(true);
        assertEquals(2,r.snapshot(0).size());
        r.scan("connection");
        r.finished(false);
        r.scan("manual");
        r.finished(true);
        assertFalse(r.snapshot(0).containsKey("connectionScanFinishedAt"));
        r.attachment(false);
        assertEquals(1,r.snapshot(0).size());
    }
}
