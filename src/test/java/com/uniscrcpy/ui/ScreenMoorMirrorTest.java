package com.uniscrcpy.ui;

import com.uniscrcpy.adapter.DeviceCaps;
import javafx.animation.Animation.Status;
import javafx.application.Platform;
import javafx.scene.image.ImageView;
import javafx.scene.input.MouseButton;
import javafx.scene.input.MouseEvent;
import javafx.scene.input.PickResult;
import javafx.scene.shape.SVGPath;
import javafx.stage.Stage;
import javafx.util.Duration;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import static org.assertj.core.api.Assertions.assertThat;

class ScreenMoorMirrorTest {
    @Test void toolbarAndScreenshotFeedbackStayBoundToTheVirtualWindow() throws Exception {
        org.junit.jupiter.api.Assumptions.assumeTrue("Monocle".equals(System.getProperty("glass.platform"))
                && "Headless".equals(System.getProperty("monocle.platform")));
        SideToolbarTest.initToolkit();
        // Other tests in this JVM still need the FX thread after this virtual stage closes.
        Platform.setImplicitExit(false);
        var task = new FutureTask<Void>(() -> {
            var pinned = new java.util.concurrent.atomic.AtomicBoolean();
            Runnable noop = () -> {};
            var actions = new SideToolbar.Actions(noop, noop, noop, noop, noop, noop, noop, noop,
                    noop, noop, noop, noop, () -> pinned.set(!pinned.get()), noop, pinned::get, () -> false);
            var pane = new ScreenMoorMirror(new ImageView(), actions,
                    SideToolbar.menuEntries(actions, DeviceCaps.harmony()), false);
            var stage = new Stage();
            try {
                stage.setScene(pane.floatingScene(stage, 410, 660));
                stage.show(); // Monocle Headless virtual stage.
                pane.bindTitleBar(ignored -> {}, () -> javafx.geometry.Point2D.ZERO);
                var edge = new MouseEvent(MouseEvent.MOUSE_MOVED, 80, 3, 80, 3, MouseButton.NONE, 0,
                        false, false, false, false, false, false, false, false, false, false,
                        new PickResult(pane.display, 80, 3));
                pane.display.fireEvent(edge);
                assertThat(pane.shot.getScene().getWindow().isShowing()).isTrue();
                var pin = (javafx.scene.control.Button) pane.shot.getParent().lookup("#pin");
                pin.fire();
                assertThat(pinned.get()).isTrue();
                var camera = pane.shot.getGraphic();
                pane.feedback("mw.shotSaving", "Saving");
                pane.feedback("mw.shotSaved", "Saved");
                assertThat(pane.shot.getGraphic()).isInstanceOf(SVGPath.class).isNotSameAs(camera);
                pane.feedback("mw.shotSaving", "Saving again");
                assertThat(pane.shot.getGraphic()).isSameAs(camera);
                pane.feedback("mw.shotFail", "Failed");
                assertThat(pane.shot.getGraphic()).isSameAs(camera);
            } finally {
                pane.dispose();
                stage.hide();
            }
            assertThat(stage.isShowing()).isFalse();
            return null;
        });
        Platform.runLater(task);
        task.get(10, TimeUnit.SECONDS);
    }

    @Test void waitingMotionTracksVideoAndStopsOnFailureOrClose() throws Exception {
        SideToolbarTest.initToolkit();
        var task = new FutureTask<Void>(() -> {
            Runnable noop = () -> {};
            var actions = new SideToolbar.Actions(noop, noop, noop, noop, noop, noop, noop, noop,
                    noop, noop, noop, noop, noop, noop, () -> false, () -> false);
            var renderer = new com.uniscrcpy.core.render.FrameRenderer();
            var image = renderer.getView();
            var pane = new ScreenMoorMirror(image, actions, SideToolbar.menuEntries(actions, DeviceCaps.harmony()), false);
            renderer.onFramePresented(pane::framePresented);
            var frame = new com.uniscrcpy.core.decode.VideoFrame(8, 8, java.nio.IntBuffer.allocate(64), 0, 1);
            var motion = pane.sketch;
            var waiting = Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION")) ? Status.STOPPED : Status.RUNNING;
            try {
                assertThat(motion.getStatus()).isEqualTo(waiting);
                if (waiting == Status.RUNNING) {
                    motion.jumpTo(Duration.millis(1080));
                    assertThat(motion.art.getChildren().stream().anyMatch(n -> n.getTranslateY() < -3)).isTrue();
                }
                renderer.render(frame);
                var reused = image.getImage();
                assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                assertThat(motion.art.getParent().isVisible()).isFalse();
                for (int i = 0; i < 20; i++) {
                    pane.setContentProtected(true);
                    renderer.render(frame);
                    pane.refreshLanguage();
                    assertThat(motion.art.getParent().isVisible()).isTrue();
                    assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                    pane.setContentProtected(false);
                    pane.refreshLanguage();
                    assertThat(pane.isContentCovered()).isTrue();
                    assertThat(motion.art.getParent().isVisible()).isTrue();
                    renderer.render(frame);
                    assertThat(image.getImage()).isSameAs(reused);
                    assertThat(pane.isContentCovered()).isFalse();
                    assertThat(motion.art.getParent().isVisible()).isFalse();
                }
                pane.setContentProtected(true);
                pane.sessionMessage("设备侧无画面输出");
                pane.setContentProtected(false);
                assertThat(motion.art.getParent().isVisible()).isTrue();
                renderer.render(frame);
                assertThat(motion.art.getParent().isVisible()).isTrue();
                pane.videoReady();
                var toast = (javafx.scene.control.Label) pane.lookup(".notice");
                for (String key : new String[]{"mw.shotSaving", "mw.rotateSent"}) {
                    pane.feedback(key, "Working");
                    assertThat(toast.getGraphic()).isNotNull();
                    pane.feedback("mw.shotSaved", "Done");
                    assertThat(toast.getGraphic()).isNull();
                }
                pane.feedback("mw.shotSaving", "Working");
                for (String message : new String[]{"连接中断，正在重连", "设备侧无画面输出"}) {
                    pane.sessionMessage(message);
                    assertThat(toast.isVisible()).isFalse();
                    assertThat(toast.getGraphic()).isNull();
                    assertThat(motion.getStatus()).isEqualTo(waiting);
                    assertThat(motion.art.getParent().isVisible()).isTrue();
                    pane.videoReady();
                    assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                }
                pane.sessionMessage("连接中断");
                pane.sessionMessage("连接失败");
                assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                pane.sessionMessage("连接中断");
                pane.feedback("mw.startFail", "");
                assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                pane.sessionMessage("连接中断");
            } finally {
                pane.dispose();
            }
            assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
            return null;
        });
        Platform.runLater(task);
        task.get(10, TimeUnit.SECONDS);
    }

    @Test void repeatedRotationDoesNotGrowTheViewport() {
        double edge = 660;
        for (int i=0; i<20; i++) {
            boolean portrait = i % 2 == 0;
            var size = ScreenMoorMirror.videoSize(portrait ? 411.0 / 660 : 660.0 / 411, edge, 1200, 800);
            assertThat(size).containsExactly(portrait ? 411 : 660, portrait ? 660 : 411);
            edge = Math.max(size[0], size[1]);
        }
    }

    @Test void foldAndSmallDisplaysFitWithoutCropping() {
        assertThat(ScreenMoorMirror.videoSize(1.5, 900, 600, 700)).containsExactly(600, 400);
        assertThat(ScreenMoorMirror.videoSize(0.9, 900, 900, 600)).containsExactly(540, 600);
        assertThat(ScreenMoorMirror.videoSize(1, 800, 700, 500)).containsExactly(500, 500);
        assertThat(ScreenMoorMirror.videoSize(1, 370, 340, 370)).containsExactly(340, 340);
        assertThat(ScreenMoorMirror.videoSize(0.45, 370, 340, 370)).containsExactly(167, 370);
        assertThat(ScreenMoorMirror.videoSize(2.2, 370, 340, 370)).containsExactly(340, 155);
    }
}
