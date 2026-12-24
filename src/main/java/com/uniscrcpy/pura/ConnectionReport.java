package com.uniscrcpy.pura;

import java.time.Clock;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.time.format.DateTimeFormatter;
import java.util.LinkedHashMap;
import java.util.Map;

/** Activity of this attachment only. Owned by the FX thread, never saved to disk. */
final class ConnectionReport {
    private final Clock clock;
    private final Map<String, Object> events = new LinkedHashMap<>();
    private static final DateTimeFormatter SHORT = DateTimeFormatter.ofPattern("HH:mm:ss");
    ConnectionReport() { this(Clock.systemDefaultZone()); }
    ConnectionReport(Clock clock) { this.clock = clock; }
    private String now() { return OffsetDateTime.now(clock).toString(); }
    String displayTime() { return LocalTime.now(clock).format(SHORT); }
    void attachment(boolean connected) {
        events.clear();
        if (connected) events.put("connectedAt", now());
    }
    void mirror(boolean automatic) {
        events.put("mirrorTrigger", automatic ? "connection" : "manual");
        events.remove("firstFrameAt");
    }
    void frame() { events.putIfAbsent("firstFrameAt", now()); }
    void scan(String trigger) {
        events.put("syncTrigger", trigger);
        events.put("syncStartedAt", now());
        events.remove("syncFinishedAt");
    }
    void finished(boolean completed) {
        events.put("syncFinishedAt", now());
        if (completed && "connection".equals(events.get("syncTrigger")))
            events.put("connectionScanFinishedAt", events.get("syncFinishedAt"));
    }
    Map<String,Object> snapshot(long decoded) {
        var result = new LinkedHashMap<>(events);
        result.put("decodedFrames", decoded);
        return result;
    }
}
