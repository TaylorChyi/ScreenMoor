package com.uniscrcpy.adapter.harmony;

import org.junit.jupiter.api.Test;
import java.nio.file.Path;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import static org.junit.jupiter.api.Assertions.*;

class HarmonyDisplayTest {
    @Test void normalisesLandscapeFallbackAndDropsRefreshRate() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                return command.startsWith("hidumper") ? "" : "activeMode: 2400x1080\nrefreshRate=90";
            }
        };
        assertArrayEquals(new int[]{1080, 2400}, hdc.activeDisplay("demo").orElseThrow());
    }

    @Test void ambiguousDisplayDoesNotFallBackToAFixedPanelMode() {
        var hdc = new HdcClient(Path.of("unused")) {
            @Override public String shell(String serial, String command, long timeout) {
                assertTrue(command.startsWith("hidumper"));
                return "Bounds<L,T,W,H>: 0, 0, 980, 980\nBounds<L,T,W,H>: 0, 0, 1320, 2120";
            }
        };
        assertTrue(hdc.activeDisplay("demo").isEmpty());
    }

    @Test void coverInnerAndWidePanelUsePhysicalPixelsEvenForDownsampledVideo() throws Exception {
        var current = new java.util.concurrent.atomic.AtomicReference<>(new int[]{980, 980});
        var gestures = new LinkedBlockingQueue<int[]>();
        try (var display = new HarmonyDisplay(current.get(), () -> Optional.of(current.get()), gestures::add, 10)) {
            for (int[] shape : new int[][]{{980, 980}, {1320, 2120}, {2120, 1320}, {1080, 2520},
                    {2048, 2160}, {3120, 2080}, {2080, 3120}, {720, 720}}) {
                synchronized (display) {
                    gestures.clear();
                    current.set(new int[]{Math.min(shape[0], shape[1]), Math.max(shape[0], shape[1])});
                    display.frameChanged(shape[0] / 2, shape[1] / 2);
                }
                assertArrayEquals(shape, gestures.poll(2, TimeUnit.SECONDS));
                // Rotation alone can be applied immediately and verified again by the probe.
                synchronized (display) { assertArrayEquals(current.get(), display.basis()); }
            }
        }
    }

    @Test void stalePanelAndBurstOfFramesOnlyApplyTheFinalProbe() throws Exception {
        var started = new CountDownLatch(1);
        var proceed = new CountDownLatch(1);
        var calls = new AtomicInteger();
        var gestures = new LinkedBlockingQueue<int[]>();
        try (var display = new HarmonyDisplay(new int[]{980, 980}, () -> {
            if (calls.incrementAndGet() == 1) {
                started.countDown();
                try { proceed.await(3, TimeUnit.SECONDS); }
                catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); }
                return Optional.of(new int[]{1320, 2120});
            }
            return Optional.of(new int[]{2080, 3120});
        }, gestures::add, 20)) {
            display.frameChanged(756, 1216);
            assertTrue(started.await(2, TimeUnit.SECONDS));
            for (int i = 0; i < 1000; i++) display.frameChanged(1100 + i, 2400);
            display.frameChanged(1560, 1040);
            assertArrayEquals(new int[]{0, 0}, display.basis());
            proceed.countDown();
            assertArrayEquals(new int[]{3120, 2080}, gestures.poll(2, TimeUnit.SECONDS));
            assertEquals(2, calls.get());
            synchronized (display) { assertArrayEquals(new int[]{2080, 3120}, display.basis()); }
        }
    }

    @Test void recoversOnDemandAfterTwoUnavailableReadsAndAStaticFrame() throws Exception {
        var calls = new AtomicInteger();
        var results = new LinkedBlockingQueue<int[]>();
        try (var display = new HarmonyDisplay(new int[2], () -> calls.incrementAndGet() <= 2
                ? Optional.empty() : Optional.of(new int[]{1220, 2700}), results::add, 10)) {
            display.frameChanged(610, 1350);
            assertNull(results.poll(150, TimeUnit.MILLISECONDS));
            assertEquals(2, calls.get());
            assertArrayEquals(new int[2], display.inputBasis());
            assertArrayEquals(new int[]{1220, 2700}, results.poll(2, TimeUnit.SECONDS));
            assertEquals(3, calls.get());
        }
    }

    @Test void retriesOnceWhenFirstReadStillReportsCoverAndDoesNotReopenAfterClose() throws Exception {
        var calls = new AtomicInteger();
        var gestures = new LinkedBlockingQueue<int[]>();
        var display = new HarmonyDisplay(new int[]{980, 980}, () -> Optional.of(
                calls.incrementAndGet() == 1 ? new int[]{980, 980} : new int[]{1320, 2120}), gestures::add, 10);
        try (display) {
            display.frameChanged(756, 1216);
            assertArrayEquals(new int[]{1320, 2120}, gestures.poll(2, TimeUnit.SECONDS));
            assertEquals(2, calls.get());
        }
        display.frameChanged(1216, 756);
        assertTrue(gestures.isEmpty());
    }
}
