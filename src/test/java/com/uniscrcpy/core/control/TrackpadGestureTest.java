package com.uniscrcpy.core.control;

import com.uniscrcpy.adapter.ControlChannel;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

import java.lang.reflect.Proxy;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;

class TrackpadGestureTest {
    private final ScheduledThreadPoolExecutor queue = new ScheduledThreadPoolExecutor(1);
    private final LinkedBlockingQueue<String> events = new LinkedBlockingQueue<>();
    private Runnable onMove = () -> {};
    private final ControlChannel controller = (ControlChannel) Proxy.newProxyInstance(
            ControlChannel.class.getClassLoader(), new Class<?>[]{ControlChannel.class}, (proxy, method, args) -> {
                events.add(method.getName() + ":" + args[0] + "," + args[1]);
                if (method.getName().equals("touchMove")) onMove.run();
                return null;
            });
    private final TrackpadGesture gesture = new TrackpadGesture(controller, queue, () -> {});

    TrackpadGestureTest() {
        queue.setRemoveOnCancelPolicy(true);
    }

    @AfterEach
    void close() {
        queue.shutdownNow();
    }

    private void expect(String... expected) throws InterruptedException {
        for (String event : expected) {
            assertThat(events.poll(2, TimeUnit.SECONDS)).isEqualTo(event);
        }
    }

    private void move(double dy) {
        gesture.move(600, 1400, 1272, 2860, dy);
    }

    @Test
    void horizontalDragFollowsDeltaAndReleasesAtLastPosition() throws Exception {
        gesture.begin();
        gesture.move(600, 1400, 1272, 2860, -80, true);
        gesture.finish().get(2, TimeUnit.SECONDS);
        expect("touchDown:600,1400", "touchMove:520,1400", "touchUp:520,1400");
    }

    @Test
    void explicitContactSurvivesPauseAndLiftsOnFinish() throws Exception {
        gesture.begin();
        move(-40);
        expect("touchDown:600,1400", "touchMove:600,1360");
        assertThat(events.poll(180, TimeUnit.MILLISECONDS)).isNull();
        move(-10);
        expect("touchMove:600,1350");
        gesture.finish().get(2, TimeUnit.SECONDS);
        expect("touchUp:600,1350");
        assertThat(events).isEmpty();
    }

    @Test
    void finishFlushesQueuedNetMotionBeforeLiftAndNextContact() throws Exception {
        gesture.begin();
        move(-40);
        expect("touchDown:600,1400", "touchMove:600,1360");
        var unblock = new CountDownLatch(1);
        queue.submit(() -> unblock.await(2, TimeUnit.SECONDS));
        move(-25);
        move(5);
        var finished = gesture.finish();
        gesture.begin();
        move(40);
        var second = gesture.finish();
        try {
            assertThat(events).isEmpty();
        } finally {
            unblock.countDown();
        }
        finished.get(2, TimeUnit.SECONDS);
        expect("touchMove:600,1340", "touchUp:600,1340",
                "touchDown:600,1400", "touchMove:600,1440");
        second.get(2, TimeUnit.SECONDS);
        expect("touchUp:600,1440");
    }

    @Test
    void slowDeviceCoalescesFractionalMovesAndReversalWithoutReplayingOldSteps() throws Exception {
        var unblock = new CountDownLatch(1);
        onMove = () -> {
            try {
                unblock.await(2, TimeUnit.SECONDS);
            } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
            }
        };
        try {
            move(40);
            expect("touchDown:600,1400", "touchMove:600,1440");
            for (int i = 0; i < 500; i++) move(0.25);
            for (int i = 0; i < 1000; i++) move(-0.25);
            assertThat(queue.getQueue()).hasSize(1);
        } finally {
            unblock.countDown();
        }
        expect("touchMove:600,1315", "touchUp:600,1315");
        assertThat(events).isEmpty();
        assertThat(queue.getQueue()).isEmpty();
    }

    @Test
    void smallDeltasAccumulateBeforeContactThenAllowSinglePixelCorrection() throws Exception {
        for (int i = 0; i < 8; i++) move(-4);
        expect("touchDown:600,1400");
        // Input may span several frames. After the initial press every pixel must be retained.
        String event;
        do {
            event = events.poll(2, TimeUnit.SECONDS);
            assertThat(event).startsWith("touchMove:600,");
        } while (!event.endsWith(",1368"));
        move(1);
        expect("touchMove:600,1369", "touchUp:600,1369");
    }

    @Test
    void separateSmallFramesAccumulateUntilContactThreshold() throws Exception {
        gesture.begin();
        for (int i = 0; i < 7; i++) {
            move(-4);
            Thread.sleep(25);
        }
        expect("touchDown:600,1400", "touchMove:600,1372");
        gesture.finish().get(2, TimeUnit.SECONDS);
        expect("touchUp:600,1372");
    }

    @Test
    void cancelAfterFinishDropsQueuedLastMotion() throws Exception {
        gesture.begin();
        move(-40);
        expect("touchDown:600,1400", "touchMove:600,1360");
        var unblock = new CountDownLatch(1);
        queue.submit(() -> unblock.await(2, TimeUnit.SECONDS));
        move(-20);
        gesture.finish();
        var cancelled = gesture.cancel();
        unblock.countDown();
        cancelled.get(2, TimeUnit.SECONDS);
        expect("touchUp:600,1360");
        assertThat(events).isEmpty();
    }

    @Test
    void cancelDropsUnsentMotionAndReleasesBeforeNextClick() throws Exception {
        move(-50);
        expect("touchDown:600,1400", "touchMove:600,1350");
        var unblock = new CountDownLatch(1);
        queue.submit(() -> unblock.await(2, TimeUnit.SECONDS));
        move(-100);
        var released = gesture.cancel();
        queue.execute(() -> controller.touchDown(12, 34));
        unblock.countDown();
        released.get(2, TimeUnit.SECONDS);
        expect("touchUp:600,1350", "touchDown:12,34");
        assertThat(queue.getQueue()).isEmpty();
    }

    @Test
    void landscapeDragReanchorsInsideSafeBoundsAndKeepsItsDirection() throws Exception {
        gesture.move(0, 0, 2860, 1272, -100);
        expect("touchDown:318,529", "touchMove:318,429");
        gesture.move(0, 0, 2860, 1272, -300);
        expect("touchUp:318,429", "touchDown:318,618", "touchMove:318,318", "touchUp:318,318");
    }

    @Test
    void failedMoveReleasesContactAndAllowsNextGesture() throws Exception {
        onMove = () -> { throw new IllegalStateException("simulated disconnect"); };
        move(60);
        expect("touchDown:600,1400", "touchMove:600,1460", "touchUp:600,1400");
        onMove = () -> {};
        move(-60);
        expect("touchDown:600,1400", "touchMove:600,1340", "touchUp:600,1340");
    }
}
