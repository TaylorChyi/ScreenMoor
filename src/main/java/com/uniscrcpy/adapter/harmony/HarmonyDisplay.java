package com.uniscrcpy.adapter.harmony;

import java.util.Optional;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;
import java.util.function.Supplier;

/** Tracks the physical injection space separately from the scaled video stream. */
final class HarmonyDisplay implements AutoCloseable {
    private static final int[] UNKNOWN = {0, 0};
    private final ScheduledThreadPoolExecutor worker = new ScheduledThreadPoolExecutor(1,
            Thread.ofPlatform().daemon().name("harmony-display").factory());
    private final Supplier<Optional<int[]>> query;
    private final Consumer<int[]> gestureBounds;
    private final long delayMs;
    private ScheduledFuture<?> pending;
    private long generation;
    private int frameWidth, frameHeight;
    private boolean closed;
    private int[] panel;
    private volatile int[] basis;

    HarmonyDisplay(int[] initial, Supplier<Optional<int[]>> query, Consumer<int[]> gestureBounds, long delayMs) {
        panel = basis = initial;
        this.query = query;
        this.gestureBounds = gestureBounds;
        this.delayMs = delayMs;
        worker.setRemoveOnCancelPolicy(true);
    }

    /** Portrait basis for CoordinateMapper. Zeroes suppress new touches during a panel switch. */
    int[] basis() { return basis; }

    // A device can stay on its old panel longer than both probes. Only new input
    // restarts a failed read. Never replay the original click on the new screen.
    synchronized int[] inputBasis() {
        if (closed) return UNKNOWN;
        if (basis == UNKNOWN && pending == null && frameWidth > 0) {
            long token = generation;
            int w = frameWidth, h = frameHeight;
            pending = worker.schedule(() -> refresh(token, w, h, false), delayMs, TimeUnit.MILLISECONDS);
        }
        return basis;
    }

    private static boolean matches(int[] size, int w, int h) {
        if (size[0] <= 0 || size[1] <= 0) return false;
        // Allow codec alignment and decoder downsampling, but reject the previous panel.
        double a = (double) size[0] * Math.max(w, h);
        double b = (double) size[1] * Math.min(w, h);
        return Math.abs(a - b) <= Math.max(a, b) * 0.03;
    }

    private void publish(int[] size, int w, int h) {
        gestureBounds.accept(w > h ? new int[]{size[1], size[0]} : size);
        basis = panel = size;
    }

    synchronized void frameChanged(int w, int h) {
        if (closed || w <= 0 || h <= 0) return;
        frameWidth = w;
        frameHeight = h;
        if (matches(panel, w, h)) publish(panel, w, h);
        else basis = UNKNOWN;
        long token = ++generation;
        if (pending != null) pending.cancel(false);
        pending = worker.schedule(() -> refresh(token, w, h, true), delayMs, TimeUnit.MILLISECONDS);
    }

    private void refresh(long token, int w, int h, boolean retry) {
        Optional<int[]> observed;
        try {
            observed = query.get();
        } catch (RuntimeException unavailable) {
            observed = Optional.empty();
        }
        synchronized (this) {
            if (closed || token != generation) return;
            pending = null;
            if (observed.isPresent() && matches(observed.get(), w, h)) {
                publish(observed.get(), w, h);
            } else if (retry && basis == UNKNOWN) {
                // The last animation frame can precede the display service update.
                pending = worker.schedule(() -> refresh(token, w, h, false), delayMs, TimeUnit.MILLISECONDS);
            }
        }
    }

    @Override public synchronized void close() {
        closed = true;
        worker.shutdownNow();
    }
}
