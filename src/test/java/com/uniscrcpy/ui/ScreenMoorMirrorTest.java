package com.uniscrcpy.ui;

import com.uniscrcpy.adapter.DeviceCaps;
import javafx.animation.Animation.Status;
import javafx.application.Platform;
import javafx.scene.image.ImageView;
import javafx.scene.image.WritableImage;
import javafx.util.Duration;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import static org.assertj.core.api.Assertions.assertThat;

class ScreenMoorMirrorTest {
    @Test void waitingMotionTracksVideoAndStopsOnFailureOrClose() throws Exception {
        SideToolbarTest.initToolkit();
        var task = new FutureTask<Void>(() -> {
            Runnable noop = () -> {};
            var actions = new SideToolbar.Actions(noop, noop, noop, noop, noop, noop, noop, noop,
                    noop, noop, noop, noop, noop, noop, () -> false, () -> false);
            var image = new ImageView();
            var pane = new ScreenMoorMirror(image, actions, SideToolbar.menuEntries(actions, DeviceCaps.harmony()), false);
            var motion = pane.sketch;
            var waiting = Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION")) ? Status.STOPPED : Status.RUNNING;
            try {
                assertThat(motion.getStatus()).isEqualTo(waiting);
                if (waiting == Status.RUNNING) {
                    motion.jumpTo(Duration.millis(1080));
                    assertThat(motion.art.getChildren().stream().anyMatch(n -> n.getTranslateY() < -3)).isTrue();
                }
                image.setImage(new WritableImage(8, 8));
                assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                assertThat(motion.art.getParent().isVisible()).isFalse();
                for (int i = 0; i < 20; i++) {
                    pane.setContentProtected(true);
                    image.setImage(new WritableImage(8, 8));
                    pane.refreshLanguage();
                    assertThat(motion.art.getParent().isVisible()).isTrue();
                    assertThat(motion.getStatus()).isEqualTo(Status.STOPPED);
                    pane.setContentProtected(false);
                    assertThat(motion.art.getParent().isVisible()).isFalse();
                }
                pane.setContentProtected(true);
                pane.sessionMessage("设备侧无画面输出");
                pane.setContentProtected(false);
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
    }
}
