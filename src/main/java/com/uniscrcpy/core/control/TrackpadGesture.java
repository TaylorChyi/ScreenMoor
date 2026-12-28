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
    // Only devices without gesture boundaries need an idle timeout.
    static final long FALLBACK_NS = TimeUnit.MILLISECONDS.toNanos(120);
    private static final long STALE_NS = TimeUnit.MILLISECONDS.toNanos(500);

    private final ControlChannel controller;
    private final ScheduledExecutorService queue;
    private final Runnable activity;

    // Shared with JavaFX. Never hold this lock while calling the device.
    private double pixels;
    private boolean horizontal;
    private int x, y, width, height;
    private long lastInput, nextFrame, generation, cancelledThrough;
    private ScheduledFuture<?> frame;
    private boolean phaseActive;
    private CompletableFuture<Void> released = CompletableFuture.completedFuture(null);

    // Only accessed on the serial control queue.
    private boolean down;
    private boolean activeHorizontal;
    private int fingerX, fingerY, screenWidth, screenHeight;
    private ScheduledFuture<?> lift;

    TrackpadGesture(ControlChannel controller, ScheduledExecutorService queue, Runnable activity) {
        this.controller = controller;
        this.queue = queue;
        this.activity = activity;
    }

    synchronized void begin() {
        // A new physical contact must not inherit the previous phone contact.
        finish();
        phaseActive = true;
    }

    synchronized void move(int x, int y, int width, int height, double dy) {
        move(x, y, width, height, dy, false);
    }

    synchronized void move(int x, int y, int width, int height, double delta, boolean horizontal) {
        if (width < 4 || height < 4 || !Double.isFinite(delta) || delta == 0 || queue.isShutdown()) return;
        long now = System.nanoTime();
        if (width != this.width || height != this.height || horizontal != this.horizontal ||
                (!phaseActive && now - lastInput > FALLBACK_NS)) {
            pixels = 0;
        }
        this.horizontal = horizontal;
        this.x = x;
        this.y = y;
        this.width = width;
        this.height = height;
        lastInput = now;
        // Keep a single net displacement, including fractional pixels. Never replay a backlog.
        int length = horizontal ? width : height;
        pixels = Math.clamp(pixels + delta, -length / 2.0, length / 2.0);
        if (frame == null) {
            long token = generation;
            frame = queue.schedule(() -> flush(token), Math.max(0, nextFrame - now), TimeUnit.NANOSECONDS);
        }
    }

    private record Motion(int x, int y, int width, int height, int step, boolean horizontal) {
        int pad() { return Math.min(EDGE_PAD_PX, Math.min(width, height) / 4); }
        int bottom() { return (horizontal ? width : height) - 1 - pad(); }
        // About 8 vp on a 412 vp wide display. Once pressed, allow single-pixel corrections.
        int threshold() { return Math.max(4, Math.round(Math.min(width, height) * 8f / 412)); }
    }

    private Motion pendingMotion() {
        int step = (int) Math.round(pixels);
        if (step == 0) return null;
        return new Motion(x, y, width, height, step, horizontal);
    }

    private boolean startsContact(Motion motion) {
        int target = (motion.horizontal() ? fingerX : fingerY) + motion.step();
        return !down || activeHorizontal != motion.horizontal()
                || motion.width() != screenWidth || motion.height() != screenHeight
                || target < motion.pad() || target > motion.bottom();
    }

    private void flush(long token) {
        Motion motion;
        boolean fallback;
        synchronized (this) {
            if (token != generation) return;
            frame = null;
            long now = System.nanoTime();
            fallback = !phaseActive;
            if (now - lastInput > (fallback && down ? FALLBACK_NS : STALE_NS)) {
                pixels = 0;
                return;
            }
            motion = pendingMotion();
            if (motion == null) return;
            if (startsContact(motion) && Math.abs(motion.step()) < motion.threshold()) return;
            pixels -= motion.step();
            nextFrame = now + FRAME_NS;
        }
        sendMove(motion, fallback);
    }

    private void sendMove(Motion motion, boolean fallback) {
        int w = motion.width(), h = motion.height();
        boolean axisX = motion.horizontal();
        int step = motion.step();
        int pad = motion.pad(), bottom = motion.bottom();
        boolean start = startsContact(motion);
        if (start && Math.abs(step) < motion.threshold()) return;
        // Leave room for further motion, including after reaching a screen edge.
        int room = Math.min(bottom - pad, Math.max(Math.abs(step), (bottom - pad) / 3));
        int startAxis = step < 0 ? Math.clamp(axisX ? motion.x() : motion.y(), pad + room, bottom)
                : Math.clamp(axisX ? motion.x() : motion.y(), pad, bottom - room);
        int startX = axisX ? startAxis : Math.clamp(motion.x(), pad, w - 1 - pad);
        int startY = axisX ? Math.clamp(motion.y(), pad, h - 1 - pad) : startAxis;
        step = Math.clamp(step, pad - bottom, bottom - pad);
        try {
            activity.run();
            if (start) {
                release();
                fingerX = startX;
                fingerY = startY;
                screenWidth = w;
                screenHeight = h;
                down = true;
                activeHorizontal = axisX;
                controller.touchDown(fingerX, fingerY);
            }
            controller.touchMove(fingerX + (axisX ? step : 0), fingerY + (axisX ? 0 : step));
            if (axisX) fingerX += step;
            else fingerY += step;
            if (lift != null) lift.cancel(false);
            lift = fallback ? queue.schedule(this::release, FALLBACK_NS, TimeUnit.NANOSECONDS) : null;
        } catch (RuntimeException ex) {
            release();
            log.warn("trackpad drag failed: {}", ex.toString());
        }
    }

    synchronized CompletableFuture<Void> finish() {
        phaseActive = false;
        if (lastInput == 0 || queue.isShutdown()) return released;
        long token = ++generation, last = lastInput;
        if (frame != null) frame.cancel(false);
        frame = null;
        Motion remaining = pendingMotion();
        lastInput = nextFrame = 0;
        pixels = 0;
        // Snapshot the final displacement before JavaFX can start the next gesture.
        // Only cancellation (e.g. a privacy cover) invalidates an ordinary finish.
        released = CompletableFuture.runAsync(() -> {
            boolean stale;
            synchronized (this) {
                stale = token <= cancelledThrough || System.nanoTime() - last > STALE_NS;
            }
            if (!stale && remaining != null) sendMove(remaining, false);
            release();
        }, queue);
        return released;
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
        phaseActive = false;
        cancelledThrough = generation;
        if (lastInput == 0 || queue.isShutdown()) return released;
        generation++;
        lastInput = nextFrame = 0;
        pixels = 0;
        if (frame != null) frame.cancel(false);
        frame = null;
        released = CompletableFuture.runAsync(this::release, queue);
        return released;
    }
}
