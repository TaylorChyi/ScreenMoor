// Modified by ScreenMoor to deliver only newly decoded frames.
package com.uniscrcpy.core.render;

import com.uniscrcpy.core.decode.DecoderPump;
import com.uniscrcpy.core.decode.VideoFrame;
import javafx.application.Platform;

import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Consumer;
import java.util.function.LongConsumer;

/**
 * A single queued FX update consumes the latest frame. Static images need no timer.
 * 渲染永远只发生在 FX 线程。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class RenderScheduler {

    private final DecoderPump pump;
    private final FrameRenderer renderer;
    private final AtomicBoolean pending = new AtomicBoolean();
    private final AtomicLong displayed = new AtomicLong();
    private volatile boolean running;
    private long lastSequence = -1;
    private Consumer<VideoFrame> frameHook;
    private LongConsumer statsListener;
    private long previousTime;
    private boolean idle;

    public RenderScheduler(DecoderPump pump, FrameRenderer renderer) {
        this.pump = pump;
        this.renderer = renderer;
    }

    public void setStatsListener(LongConsumer listener) { statsListener = listener; }
    public void setFrameHook(Consumer<VideoFrame> hook) { frameHook = hook; }

    public synchronized void start() {
        if (running) return;
        previousTime = System.nanoTime();
        displayed.set(0);
        idle = false;
        running = true;
        pump.setFrameListener(this::schedule);
        if (pump.latestFrame() != null) schedule();
    }

    private void schedule() {
        if (!running || !pending.compareAndSet(false, true)) return;
        Platform.runLater(() -> {
            // Clear before reading: a concurrent publish either joins this draw or queues the next one.
            pending.set(false);
            if (!running) return;
            pump.withLatestFrame(frame -> {
                if (!running || frame.sequence() == lastSequence) return;
                renderer.render(frame);
                lastSequence = frame.sequence();
                displayed.incrementAndGet();
                if (frameHook != null) frameHook.accept(frame);
            });
        });
    }

    /** Called by the session clock. Report zero once when motion stops. */
    public void reportRate() {
        if (!running || statsListener == null) return;
        long now = System.nanoTime();
        long frames = displayed.getAndSet(0);
        long elapsed = Math.max(1, now - previousTime);
        previousTime = now;
        if (frames != 0 || !idle) statsListener.accept(Math.round(frames * 1e9 / elapsed));
        idle = frames == 0;
    }

    public synchronized void stop() {
        running = false;
        pump.setFrameListener(null);
    }
}
