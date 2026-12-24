package com.uniscrcpy.core.control;

import com.uniscrcpy.adapter.ControlChannel;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/** One continuous phone touch per trackpad drag. All device calls share the mouse's serial queue. */
final class TrackpadGesture {
    private static final Logger log = LoggerFactory.getLogger(TrackpadGesture.class);
    private static final long FRAME_NS = TimeUnit.MILLISECONDS.toNanos(16);
    private static final int EDGE_PAD_PX = 340;
    // Hold still before lifting, as for the wheel, so the phone does not fling on release.
    private static final long HOLD_MS = 120;

    private final ControlChannel controller;
    private final ScheduledExecutorService queue;
    private final Runnable activity;

    // Shared with JavaFX. Never hold this lock while calling the device.
    private double pixels;
    private int x, y, width, height;
    private long lastInput, nextFrame, generation;
    private ScheduledFuture<?> frame;
    private CompletableFuture<Void> cancelled = CompletableFuture.completedFuture(null);

    // Only accessed on the serial control queue.
    private boolean down;
    private int fingerX, fingerY, screenWidth, screenHeight;
    private ScheduledFuture<?> lift;

    TrackpadGesture(ControlChannel controller, ScheduledExecutorService queue, Runnable activity) {
        this.controller = controller;
        this.queue = queue;
        this.activity = activity;
    }

    synchronized void begin() {
        if (frame == null) pixels = 0;
    }

    synchronized void move(int x, int y, int width, int height, double dy) {
        if (width < 4 || height < 4 || !Double.isFinite(dy) || dy == 0 || queue.isShutdown()) return;
        long now = System.nanoTime();
        if (width != this.width || height != this.height ||
                now - lastInput > TimeUnit.MILLISECONDS.toNanos(HOLD_MS)) {
            pixels = 0;
        }
        this.x = x;
        this.y = y;
        this.width = width;
        this.height = height;
        lastInput = now;
        // Keep a single net displacement, including fractional pixels. Never replay a backlog.
        pixels = Math.clamp(pixels + dy, -height / 2.0, height / 2.0);
        if (frame == null) {
            long token = generation;
            frame = queue.schedule(() -> flush(token), Math.max(0, nextFrame - now), TimeUnit.NANOSECONDS);
        }
    }

    private void flush(long token) {
        int step, startX, startY, w, h;
        boolean start;
        synchronized (this) {
            if (token != generation) return;
            frame = null;
            long now = System.nanoTime();
            if (now - lastInput > TimeUnit.MILLISECONDS.toNanos(HOLD_MS)) {
                pixels = 0;
                return;
            }
            w = width;
            h = height;
            int pad = Math.min(EDGE_PAD_PX, Math.min(w, h) / 4);
            int bottom = h - 1 - pad;
            step = (int) Math.round(pixels);
            if (step == 0) return;
            start = !down || w != screenWidth || h != screenHeight
                    || fingerY + step < pad || fingerY + step > bottom;
            // About 8 vp on a 412 vp wide display. Once pressed, allow single-pixel corrections.
            int threshold = Math.max(4, Math.round(Math.min(w, h) * 8f / 412));
            if (start && Math.abs(step) < threshold) return;
            pixels -= step;
            nextFrame = now + FRAME_NS;
            // Leave room for further motion, including after reaching a screen edge.
            int room = Math.min(bottom - pad, Math.max(Math.abs(step), (bottom - pad) / 3));
            startX = Math.clamp(x, pad, w - 1 - pad);
            startY = step < 0 ? Math.clamp(y, pad + room, bottom) : Math.clamp(y, pad, bottom - room);
            step = Math.clamp(step, pad - bottom, bottom - pad);
        }
        try {
            activity.run();
            if (start) {
                release();
                fingerX = startX;
                fingerY = startY;
                screenWidth = w;
                screenHeight = h;
                down = true;
                controller.touchDown(fingerX, fingerY);
            }
            controller.touchMove(fingerX, fingerY + step);
            fingerY += step;
            if (lift != null) lift.cancel(false);
            lift = queue.schedule(this::release, HOLD_MS, TimeUnit.MILLISECONDS);
        } catch (RuntimeException ex) {
            release();
            log.warn("trackpad drag failed: {}", ex.toString());
        }
    }

    private void release() {
        if (lift != null) lift.cancel(false);
        lift = null;
        if (!down) return;
        down = false;
        try {
            controller.touchUp(fingerX, fingerY);
        } catch (RuntimeException ex) {
            log.warn("trackpad release failed: {}", ex.toString());
        }
    }

    synchronized CompletableFuture<Void> cancel() {
        if (lastInput == 0 || queue.isShutdown()) return cancelled;
        generation++;
        lastInput = nextFrame = 0;
        pixels = 0;
        if (frame != null) frame.cancel(false);
        frame = null;
        cancelled = CompletableFuture.runAsync(this::release, queue);
        return cancelled;
    }
}
