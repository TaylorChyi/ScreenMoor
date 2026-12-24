package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.file.*;
import java.util.Arrays;
import java.util.concurrent.*;

/** Shared by short-lived PhoneFiles requests. Only a file operation can open USB. */
final class MtpAccess {
    interface Connect { MtpDevice open(Path library, String serial) throws IOException; }
    interface Read<T> { T run(MtpDevice device) throws IOException; }

    private static final ScheduledThreadPoolExecutor TIMER = new ScheduledThreadPoolExecutor(
            1, Thread.ofPlatform().daemon().name("ScreenMoor MTP release").factory());
    static final MtpAccess SHARED = new MtpAccess(MtpAccess::connect, 4000);
    static {
        TIMER.setRemoveOnCancelPolicy(true);
        Runtime.getRuntime().addShutdownHook(new Thread(SHARED::release, "ScreenMoor MTP exit"));
    }

    private final Connect connect;
    private final int idleMillis;
    private Path library;
    private String serial;
    private MtpDevice device;
    private long nextAttempt;
    private ScheduledFuture<?> expiry;
    private long generation;

    MtpAccess(Connect connect, int idleMillis) {
        this.connect = connect;
        this.idleMillis = idleMillis;
    }

    private static MtpDevice connect(Path library, String serial) throws IOException {
        // Load only the project's own bundled dependency, even when HDC was
        // supplied by a caller or a previous installation extracted it.
        try (var bundled = MtpAccess.class.getResourceAsStream("/hdc/mac-arm64/libusb_shared.dylib")) {
            if (bundled == null || !Files.isRegularFile(library, LinkOption.NOFOLLOW_LINKS))
                throw new IOException("MTP 组件不可用");
            byte[] expected = bundled.readAllBytes();
            try (var file = Files.newInputStream(library, LinkOption.NOFOLLOW_LINKS)) {
                if (!Arrays.equals(expected, file.readNBytes(expected.length + 1)))
                    throw new IOException("MTP 组件版本不匹配");
            }
        }
        return new MtpDevice(MtpUsb.open(library, serial));
    }

    // A null result selects the existing HDC path. Failures never cause a
    // second MTP attempt on the same request or an unbounded background retry.
    synchronized <T> T attempt(HdcClient hdc, String target, Read<T> read) throws IOException {
        if (Thread.currentThread().isInterrupted()) throw new IOException("操作已取消");
        Path candidate = hdc.hdcPath().resolveSibling("libusb_shared.dylib");
        if (!target.equals(serial) || !candidate.equals(library)) {
            release();
            serial = target;
            library = candidate;
        }
        if (device == null && nextAttempt != 0 && System.nanoTime() - nextAttempt < 0) return null;
        if (expiry != null) expiry.cancel(false);
        try {
            if (device == null) device = connect.open(library, serial);
            return read.run(device);
        } catch (IOException | RuntimeException | LinkageError unavailable) {
            release();
            nextAttempt = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
            if (Thread.currentThread().isInterrupted()) throw new IOException("操作已取消", unavailable);
            return null;
        } finally {
            if (device != null) {
                long token = ++generation;
                expiry = TIMER.schedule(() -> expire(token), idleMillis, TimeUnit.MILLISECONDS);
            }
        }
    }

    private synchronized void expire(long token) { if (generation == token) release(); }

    void detach() { TIMER.execute(this::release); }

    synchronized void release() {
        ++generation;
        if (expiry != null) expiry.cancel(false);
        expiry = null;
        nextAttempt = 0;
        if (device != null) device.close();
        device = null;
    }
}
