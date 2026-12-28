package com.uniscrcpy.core.decode;

import com.uniscrcpy.core.render.FrameRenderer;
import com.uniscrcpy.core.render.RenderScheduler;
import com.uniscrcpy.diag.DiagnosticEvent.Type;
import com.uniscrcpy.diag.DiagnosticRegistry;
import javafx.application.Platform;
import org.junit.jupiter.api.Test;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

class MacVideoTest {
    // Two original, synthetic libx264 baseline pictures. Top red, bottom blue. No phone or file access.
    private static byte[] nal(String hex) { return HexFormat.of().parseHex("00000001" + hex); }
    private static final byte[] LANDSCAPE = nal("6742c00bda0a36c044000003000400000300f23c50aa80");
    private static final byte[] PORTRAIT = nal("6742c00bda1856c044000003000400000300f23c50aa80");
    private static final byte[] PPS = nal("68ce0fc8");
    private static final byte[] WIDE = nal("6588843a118a000218f1c00040f63800087949c9c9c9c9c9c9c9c9d75d75d75d75d75d75d75d75d75d75cd8a00021471c000453a3800088fdadadadadadadadadad75d75d75d75d75d75d75d75d75d75e0");
    private static final byte[] TALL = nal("6588843a118a000218f1c00040f63800087949c9c9c9c9d75d75d75d75d75d75d75d75d75d75d75d75cd8a00021471c000453a3800088fdadadadadad75d75d75d75d75d75d75d75d75d75d75d75e0");
    private static final byte[] DELTA = nal("419a202e81ec");

    private static Path hardware() {
        String path = System.getProperty("screenmoor.video.testLibrary");
        assumeTrue(path != null, "Use scripts/install-puralink.sh check for the Swift bridge");
        Path library = Path.of(path);
        assumeTrue(MacVideo.supported(library), "This machine has no H.264 hardware or Metal");
        return library;
    }

    private static void assertPicture(VideoFrame frame, int width, int height) {
        assertNotNull(frame);
        assertEquals(width, frame.width());
        assertEquals(height, frame.height());
        int top = frame.pixels().get(width * 4 + 4);
        int bottom = frame.pixels().get(width * (height - 5) + 4);
        assertEquals(255, top >>> 24);
        assertTrue((top >> 16 & 255) > 180 && (top & 255) < 60, Integer.toHexString(top));
        assertTrue((bottom & 255) > 180 && (bottom >> 16 & 255) < 60, Integer.toHexString(bottom));
    }

    @Test void nativeFramesRotateResizeAndRestart() throws Exception {
        verifyStream(hardware(), "videotoolbox-metal");
    }

    @Test void softwareFallbackAlsoPresentsTheFirstStaticPicture() throws Exception {
        verifyStream(Path.of("unavailable-video-library.dylib"), "ffmpeg");
    }

    private void verifyStream(Path library, String expectedBackend) throws Exception {
        var frames = new LinkedBlockingQueue<Long>();
        var requests = new AtomicInteger();
        String device = "synthetic-" + expectedBackend;
        var pump = new DecoderPump(device, library);
        try (pump) {
            pump.setFrameListener(() -> frames.add(pump.latestFrame().sequence()));
            pump.setKeyframeRequester(requests::incrementAndGet);
            pump.start();
            pump.onH264Frame(LANDSCAPE);
            pump.onH264Frame(PPS);
            pump.onH264Frame(WIDE);
            assertNotNull(frames.poll(5, TimeUnit.SECONDS));
            assertPicture(pump.latestFrame(), 160, 96);
            assertEquals(expectedBackend, pump.videoBackend());
            assertEquals(3, pump.consumedCount());
            pump.setOutputSizeHint(new int[]{80, 60});
            pump.onH264Frame(DELTA);
            assertNotNull(frames.poll(5, TimeUnit.SECONDS));
            assertPicture(pump.latestFrame(), 80, 48);
            pump.setOutputSizeHint(null);
            pump.onH264Frame(PORTRAIT);
            pump.onH264Frame(PPS);
            pump.onH264Frame(TALL);
            assertNotNull(frames.poll(5, TimeUnit.SECONDS));
            assertPicture(pump.latestFrame(), 96, 160);
            assertEquals(0, requests.get());
            assertEquals(0, pump.decodeFailedCount());
            var diagnostics = DiagnosticRegistry.get(device, null);
            assertEquals(2, diagnostics.errorCount(Type.DECODER_CREATED));
            assertEquals(1, diagnostics.errorCount(Type.PARAM_SETS_CHANGED));
            assertEquals("ffmpeg".equals(expectedBackend) ? 1 : 0, diagnostics.errorCount(Type.DECODE_FAILURE));
            for (int attempt = 0; attempt < 3; attempt++) {
                pump.restart();
                assertNull(pump.latestFrame());
                assertEquals("pending", pump.videoBackend());
                pump.onH264Frame(DELTA); // Must wait for an IDR, with no previous reference pictures.
                pump.onH264Frame(DELTA);
                pump.onH264Frame(TALL); // Same device can omit the unchanged parameter sets.
                assertNotNull(frames.poll(5, TimeUnit.SECONDS));
                assertEquals(attempt + 1, requests.get());
                assertEquals(1, pump.decodedCount());
                assertEquals(2, pump.droppedCount());
                assertPicture(pump.latestFrame(), 96, 160);
                assertEquals(expectedBackend, pump.videoBackend());
            }
        }
        assertNull(pump.latestFrame());
        assertEquals("pending", pump.videoBackend());
    }

    @Test void backlogDoesNotLoseRotationHeadersOrShowBrokenDeltas() throws Exception {
        var entered = new CountDownLatch(1);
        var proceed = new CountDownLatch(1);
        var next = new CountDownLatch(1);
        try (var pump = new DecoderPump(null, null)) {
            pump.setFrameListener(() -> {
                if (pump.decodedCount() > 1) next.countDown();
                else {
                    entered.countDown();
                    try { proceed.await(5, TimeUnit.SECONDS); }
                    catch (InterruptedException e) { Thread.currentThread().interrupt(); }
                }
            });
            pump.start();
            pump.onH264Frame(LANDSCAPE);
            pump.onH264Frame(PPS);
            pump.onH264Frame(WIDE);
            assertTrue(entered.await(5, TimeUnit.SECONDS));
            pump.onH264Frame(PORTRAIT);
            pump.onH264Frame(PPS);
            for (int i = 0; i < 7; i++) pump.onH264Frame(DELTA);
            pump.onH264Frame(TALL);
            proceed.countDown();
            assertTrue(next.await(5, TimeUnit.SECONDS));
            assertPicture(pump.latestFrame(), 96, 160);
            assertEquals(2, pump.decodedCount());
            assertEquals(9, pump.droppedCount());
            assertEquals(0, pump.decodeFailedCount());
        } finally { proceed.countDown(); }
    }

    @Test void queuedPicturesFromBeforeUnlockCannotReleaseTheCover() throws Exception {
        var entered = new CountDownLatch(1);
        var proceed = new CountDownLatch(1);
        var fresh = new LinkedBlockingQueue<Long>();
        try (var pump = new DecoderPump(null, null)) {
            pump.setFrameListener(() -> {
                if (entered.getCount() == 0) fresh.add(pump.latestFrame().sequence());
                else {
                    entered.countDown();
                    try { proceed.await(5, TimeUnit.SECONDS); }
                    catch (InterruptedException e) { Thread.currentThread().interrupt(); }
                }
            });
            pump.start();
            pump.onH264Frame(LANDSCAPE);
            pump.onH264Frame(PPS);
            pump.onH264Frame(WIDE);
            assertTrue(entered.await(5, TimeUnit.SECONDS));
            pump.onH264Frame(DELTA);
            pump.requireFreshFrame();
            assertNull(pump.latestFrame());
            pump.onH264Frame(WIDE);
            proceed.countDown();
            assertEquals(5L, fresh.poll(5, TimeUnit.SECONDS));
            pump.requireFreshFrame();
            pump.restart();
            pump.onH264Frame(WIDE);
            assertEquals(6L, fresh.poll(5, TimeUnit.SECONDS));
        } finally { proceed.countDown(); }
    }

    @Test void rendererUploadsOnlyNewPicturesAndReportsIdleOnce() throws Exception {
        assumeTrue("Monocle".equals(System.getProperty("glass.platform")));
        try { Platform.startup(() -> {}); } catch (IllegalStateException alreadyStarted) { /* Shared FX. */ }
        var callbacks = new LinkedBlockingQueue<Long>();
        var rates = new ArrayList<Long>();
        try (var pump = new DecoderPump(null, null)) {
            var scheduler = new RenderScheduler(pump, new FrameRenderer());
            scheduler.setFrameHook(frame -> callbacks.add(frame.sequence()));
            scheduler.setStatsListener(rates::add);
            pump.start();
            scheduler.start();
            try {
                pump.onH264Frame(LANDSCAPE);
                pump.onH264Frame(PPS);
                pump.onH264Frame(WIDE);
                assertNotNull(callbacks.poll(5, TimeUnit.SECONDS));
                scheduler.reportRate();
                scheduler.reportRate();
                scheduler.reportRate();
                assertEquals(2, rates.size());
                assertEquals(0L, rates.get(1));
                var drained = new FutureTask<>(() -> true);
                Platform.runLater(drained);
                assertTrue(drained.get(5, TimeUnit.SECONDS));
                assertTrue(callbacks.isEmpty());
                pump.onH264Frame(DELTA);
                assertNotNull(callbacks.poll(5, TimeUnit.SECONDS));
            } finally { scheduler.stop(); }
        }
    }
}
