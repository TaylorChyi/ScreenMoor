package com.uniscrcpy.ui;

import javafx.application.Platform;
import javafx.scene.Scene;
import javafx.scene.SnapshotParameters;
import javafx.scene.Node;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.image.WritableImage;
import javafx.scene.layout.StackPane;
import javafx.stage.Stage;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.awt.image.BufferedImage;
import java.nio.file.Path;
import java.util.UUID;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.prefs.Preferences;

import static org.assertj.core.api.Assertions.assertThat;

class MirrorWindowInteractionTest {
    @TempDir Path folder;

    @Test void restoresOrientationBoundsAndCleansScreenshotOverlay() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        Path image = System.getProperty("screenmoor.demo.image") == null
                ? folder.resolve("shot.png") : Path.of(System.getProperty("screenmoor.demo.image"));
        if (System.getProperty("screenmoor.demo.image") == null) {
            javax.imageio.ImageIO.write(new BufferedImage(8, 8, BufferedImage.TYPE_INT_RGB),
                    "png", image.toFile());
        }
        var prefs = Preferences.userRoot().node("screenmoor/test/mirror-" + UUID.randomUUID());
        try {
            var task = new FutureTask<Void>(() -> {
                Stage stage = new Stage();
                StackPane display = new StackPane();
                stage.setScene(new Scene(display, 300, 300));
                stage.show();
                MirrorWindowPlacement placement = new MirrorWindowPlacement(stage, null, prefs);
                try {
                    prefs.putDouble("portrait.w", 348);
                    prefs.putDouble("portrait.h", 510);
                    placement.save(); // Still waiting for the phone's first frame.
                    placement.orientation(false);
                    assertThat(stage.getWidth()).isCloseTo(348, org.assertj.core.data.Offset.offset(3.0));
                    assertThat(stage.getHeight()).isCloseTo(510, org.assertj.core.data.Offset.offset(3.0));
                    stage.setX(40); stage.setY(50); stage.setWidth(300); stage.setHeight(400);
                    placement.save();
                    placement.orientation(true);
                    stage.setX(70); stage.setY(80); stage.setWidth(480); stage.setHeight(300);
                    placement.save();
                    placement.orientation(false);
                    assertThat(stage.getWidth()).isCloseTo(300, org.assertj.core.data.Offset.offset(3.0));
                    assertThat(stage.getHeight()).isCloseTo(400, org.assertj.core.data.Offset.offset(3.0));
                    placement.orientation(true);
                    assertThat(stage.getWidth()).isCloseTo(480, org.assertj.core.data.Offset.offset(3.0));
                    assertThat(stage.getHeight()).isCloseTo(300, org.assertj.core.data.Offset.offset(3.0));
                    var motion = new MirrorWindowMotion(stage);
                    var start = MirrorWindowMotion.Bounds.of(stage);
                    var end = new MirrorWindowMotion.Bounds(45, 55, 310, 410);
                    placement.suspend(true);
                    motion.animate(start, end, () -> placement.suspend(false));
                    motion.finishNow();
                    assertThat(stage.getWidth()).isCloseTo(310, org.assertj.core.data.Offset.offset(3.0));
                    assertThat(stage.getHeight()).isCloseTo(410, org.assertj.core.data.Offset.offset(3.0));
                    var drop = new MirrorFileDrop(stage, stage.getScene(), display,
                            () -> (paths, album) -> {}, ignored -> {});
                    drop.preview(java.util.List.of(image.toFile()));
                    display.applyCss();
                    display.layout();
                    assertThat(drop.imageZones.isVisible()).isTrue();
                    assertThat(drop.imageZones.getWidth()).isGreaterThan(0);
                    String reviewDir = System.getProperty("screenmoor.review.dir");
                    if (reviewDir != null) capture(display, Path.of(reviewDir, "mirror-drop-hint.png"));
                    drop.dispose();
                    assertThat(display.getChildren()).isEmpty();
                    var preview = new MirrorShotPreview(display, stage, image, ignored -> {});
                    assertThat(display.getChildren()).hasSize(1);
                    assertThat(MirrorShotPreview.contains(previewTarget(display))).isTrue();
                    preview.dispose();
                    assertThat(display.getChildren()).isEmpty();
                    stage.setWidth(505);
                    stage.hide(); // Toolbar close dispatches onHidden without a close request.
                    placement.dispose();
                    assertThat(prefs.getDouble("landscape.w", 0)).isCloseTo(505, org.assertj.core.data.Offset.offset(3.0));
                    assertThat(prefs.getDouble("portrait.w", 0)).isCloseTo(300, org.assertj.core.data.Offset.offset(3.0));
                } finally {
                    placement.dispose();
                    stage.hide();
                }
                return null;
            });
            Platform.runLater(task);
            task.get(15, TimeUnit.SECONDS);
            if (System.getProperty("screenmoor.review.dir") != null) {
                captureShot(image);
                captureLock(image);
            }
        } finally {
            prefs.removeNode();
        }
    }

    private static Node previewTarget(StackPane display) {
        return display.lookup(".shot-thumb");
    }

    private static void captureShot(Path image) throws Exception {
        var done = new java.util.concurrent.CompletableFuture<Void>();
        Platform.runLater(() -> {
            Stage stage = new Stage();
            StackPane display = new StackPane();
            display.getStyleClass().add("mirror");
            display.getStylesheets().add(ScreenMoorMirror.STYLE);
            stage.setScene(new Scene(display, 300, 300));
            stage.show();
            var preview = new MirrorShotPreview(display, stage, image, ignored -> {});
            var thumbnail = (ImageView) previewTarget(display);
            Runnable finish = () -> {
                try {
                    assertThat(thumbnail.getImage().isError()).isFalse();
                    capture(display, Path.of(System.getProperty("screenmoor.review.dir"), "mirror-shot-preview.png"));
                    done.complete(null);
                } catch (Throwable error) {
                    done.completeExceptionally(error);
                } finally {
                    preview.dispose();
                    stage.hide();
                }
            };
            if (thumbnail.getImage().getProgress() >= 1) finish.run();
            else thumbnail.getImage().progressProperty().addListener((o, old, progress) -> {
                if (progress.doubleValue() >= 1 && !done.isDone()) finish.run();
            });
        });
        done.get(15, TimeUnit.SECONDS);
    }

    private static void captureLock(Path image) throws Exception {
        var task = new FutureTask<Void>(() -> {
            Runnable noop = () -> {};
            var actions = new SideToolbar.Actions(noop, noop, noop, noop, noop, noop, noop, noop,
                    noop, noop, noop, noop, noop, noop, () -> false, () -> false);
            var pane = new ScreenMoorMirror(new ImageView(new Image(image.toUri().toString())), actions,
                    SideToolbar.menuEntries(actions, com.uniscrcpy.adapter.DeviceCaps.harmony()), false);
            var stage = new Stage();
            try {
                stage.setScene(pane.floatingScene(stage, 410, 660));
                stage.show();
                pane.setScreenLocked(true);
                capture(pane, Path.of(System.getProperty("screenmoor.review.dir"), "mirror-locked.png"));
            } finally {
                pane.dispose();
                stage.hide();
            }
            return null;
        });
        Platform.runLater(task);
        task.get(15, TimeUnit.SECONDS);
    }

    private static void capture(Node node, Path output) throws java.io.IOException {
        node.setStyle("-fx-background-color: #20232b;");
        node.applyCss();
        WritableImage captured = node.snapshot(new SnapshotParameters(), null);
        BufferedImage pixels = new BufferedImage((int) captured.getWidth(),
                (int) captured.getHeight(), BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < pixels.getHeight(); y++) {
            for (int x = 0; x < pixels.getWidth(); x++) {
                pixels.setRGB(x, y, captured.getPixelReader().getArgb(x, y));
            }
        }
        java.nio.file.Files.createDirectories(output.getParent());
        javax.imageio.ImageIO.write(pixels, "png", output.toFile());
    }
}
