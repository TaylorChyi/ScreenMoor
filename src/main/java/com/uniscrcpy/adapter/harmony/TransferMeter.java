package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.function.LongConsumer;

/** One desktop request at a time on its worker. Previews, MCP and photo sync never sample. */
public final class TransferMeter implements AutoCloseable {
    private static final ThreadLocal<TransferMeter> ACTIVE = new ThreadLocal<>();
    private final LongConsumer report;
    private long last, completed;
    private boolean closed;

    private TransferMeter(LongConsumer report) { this.report = report; }

    public static TransferMeter track(String op, LongConsumer report) {
        return switch (op) {
            case "export", "upload", "upload-gallery", "download" -> {
                var meter = new TransferMeter(report);
                ACTIVE.set(meter);
                yield meter;
            }
            default -> null;
        };
    }

    static void uploaded(long size) {
        var meter = ACTIVE.get();
        if (meter != null) {
            meter.completed += size;
            meter.sample(meter.completed);
        }
    }

    private synchronized void sample(long bytes) {
        long now = System.nanoTime();
        if (!closed && bytes >= 0 && (last == 0 || now - last >= 350_000_000L)) {
            report.accept(bytes);
            last = now;
        }
    }

    static void progress(long bytes) {
        var meter = ACTIVE.get();
        if (meter != null) meter.sample(bytes);
    }

    // HDC is a subprocess. Only probe large uploads that are still running after one second.
    static Thread observe(HdcClient hdc, String serial, String[] args) {
        var meter = ACTIVE.get();
        if (meter == null || args.length != 4 || !"file".equals(args[0])) return null;
        boolean upload = "send".equals(args[1]);
        if (!upload && !"recv".equals(args[1])) return null;
        if (upload) {
            try { if (Files.size(Path.of(args[2])) < 1024 * 1024) return null; }
            catch (IOException ignored) { return null; }
        }
        long base = meter.completed;
        return Thread.startVirtualThread(() -> {
            try {
                while (!Thread.currentThread().isInterrupted()) {
                    Thread.sleep(upload ? 1200 : 500);
                    long size = upload ? Long.parseLong(HdcTransfer.run(hdc,serial,2,"shell",
                            "stat -c %s '" + args[3].replace("'", "'\\''") + "'").strip())
                            : Files.size(Path.of(args[3]));
                    if (!Thread.currentThread().isInterrupted()) meter.sample(base + size);
                }
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            } catch (IOException | NumberFormatException ignored) {
                // A phone can hide the destination until completion. Never guess the byte count.
            }
        });
    }

    @Override public synchronized void close() {
        closed = true;
        ACTIVE.remove();
    }
}
