package com.uniscrcpy.ui;

import javafx.application.Platform;
import javafx.scene.Scene;
import javafx.scene.SnapshotParameters;
import javafx.scene.control.Button;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.image.WritableImage;
import javafx.scene.layout.HBox;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;
import javafx.stage.Screen;
import javafx.stage.Stage;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.awt.image.BufferedImage;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

class MirrorTransferInteractionTest {
    @TempDir Path folder;

    @Test void conflictRepliesOnceAndStaleClearDoesNotDismissNextToken() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        var task = new FutureTask<Void>(() -> {
            Stage stage = new Stage();
            StackPane host = new StackPane();
            stage.setScene(new Scene(host, 282, 520));
            stage.show();
            AtomicInteger calls = new AtomicInteger();
            var conflict = new MirrorTransferConflict(host, ignored -> {});
            try {
                conflict.show(11, "example.jpg", true, (decision, all) -> {
                    assertThat(decision).isEqualTo("keep");
                    calls.incrementAndGet();
                });
                assertThat(conflict.isShowing()).isTrue();
                review(host, "mirror-conflict.png");
                var card = (VBox) host.getChildren().getLast();
                var rename = (javafx.scene.control.TextField) card.getChildren().get(3);
                var hint = (javafx.scene.control.Label) card.getChildren().get(4);
                var actions = (HBox) card.getChildren().get(5);
                var renamed = (Button) actions.getChildren().get(2);
                assertThat(renamed.isDisabled()).isTrue();
                rename.setText("../bad");
                assertThat(renamed.isDisabled()).isTrue();
                assertThat(hint.getText()).isNotBlank();
                rename.setText("example.jpg");
                assertThat(renamed.isDisabled()).isTrue();
                rename.setText("renamed.jpg");
                assertThat(renamed.isDisabled()).isFalse();
                assertThat(card.getWidth()).isLessThanOrEqualTo(host.getWidth());
                var keep = (Button) actions.getChildren().get(1);
                keep.fire();
                keep.fire();
                assertThat(calls.get()).isEqualTo(1);
                conflict.show(12, "another.jpg", false, (decision, all) -> calls.incrementAndGet());
                keep.fire();
                assertThat(calls.get()).isEqualTo(1);
                conflict.clear(11);
                assertThat(conflict.isShowing()).isTrue();
                conflict.clear(12);
                assertThat(conflict.isShowing()).isFalse();
                for (String invalid : List.of("../bad", ".hidden", "bad:name", "bad\nname", "照".repeat(86)))
                    assertThat(MirrorTransferConflict.validName(invalid)).isFalse();
                assertThat(MirrorTransferConflict.validName("new photo.jpg")).isTrue();
            } finally {
                conflict.dispose();
                stage.hide();
            }
            return null;
        });
        Platform.runLater(task);
        task.get(15, TimeUnit.SECONDS);
    }

    @Test void imageZonesAndMiniRestoreKeepTargetsVisible() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        Path image = folder.resolve("sample.png");
        BufferedImage sample = new BufferedImage(16, 16, BufferedImage.TYPE_INT_RGB);
        javax.imageio.ImageIO.write(sample, "png", image.toFile());
        var task = new FutureTask<Void>(() -> {
            Stage stage = new Stage();
            StackPane host = new StackPane();
            stage.setScene(new Scene(host, 320, 500));
            stage.show();
            var drop = new MirrorFileDrop(stage, stage.getScene(), host,
                    () -> (paths, album) -> {}, ignored -> {});
            var mini = new MirrorMiniOverlay(host, () -> {});
            try {
                drop.preview(List.of(image.toFile()));
                host.applyCss(); host.layout();
                assertThat(drop.imageZones.isVisible()).isTrue();
                assertThat(drop.imageZones.getWidth()).isGreaterThan(0);
                assertThat(((javafx.scene.control.Label) drop.imageZones.getChildren().get(1)).getText())
                        .contains("ScreenMoor");
                assertThat(MirrorFileDrop.albumAt(80, 320)).isFalse();
                assertThat(MirrorFileDrop.albumAt(250, 320)).isTrue();
                review(host, "mirror-image-zones.png");
                drop.dispose();
                mini.setMini(true);
                host.fireEvent(new javafx.scene.input.MouseEvent(javafx.scene.input.MouseEvent.MOUSE_MOVED,
                        20, 20, 20, 20, javafx.scene.input.MouseButton.NONE, 0,
                        false, false, false, false, false, false, false, false, false, false,
                        new javafx.scene.input.PickResult(host, 20, 20)));
                assertThat(mini.restore.isVisible()).isTrue();
                review(host, "mirror-mini-restore.png");
                var bounds = Screen.getPrimary().getVisualBounds();
                stage.setX(bounds.getMinX() + bounds.getWidth() / 2);
                stage.setY(bounds.getMinY() + 15);
                MirrorMiniOverlay.snapToEdge(stage);
                assertThat(stage.getY()).isCloseTo(bounds.getMinY() + 12,
                        org.assertj.core.data.Offset.offset(2.0));
            } finally {
                mini.dispose();
                drop.dispose();
                stage.hide();
            }
            return null;
        });
        Platform.runLater(task);
        task.get(15, TimeUnit.SECONDS);
    }

    @Test void screenshotCopyDecodesInBackgroundWithoutTouchingSystemClipboard() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        Path image = folder.resolve("copy.png");
        javax.imageio.ImageIO.write(new BufferedImage(32, 32, BufferedImage.TYPE_INT_RGB),
                "png", image.toFile());
        var copied = new java.util.concurrent.CompletableFuture<Boolean>();
        var stage = new java.util.concurrent.atomic.AtomicReference<Stage>();
        var preview = new java.util.concurrent.atomic.AtomicReference<MirrorShotPreview>();
        var started = new FutureTask<Void>(() -> {
            Stage window = new Stage();
            StackPane host = new StackPane();
            window.setScene(new Scene(host, 300, 300));
            window.show();
            stage.set(window);
            var card = new MirrorShotPreview(host, window, image, ignored -> {}, decoded -> {
                copied.complete(decoded.getWidth() > 0);
                return false;
            });
            preview.set(card);
            var actions = (HBox) ((VBox) host.getChildren().getLast()).getChildren().get(1);
            Button copy = (Button) actions.getChildren().getFirst();
            copy.fire();
            assertThat(copy.isDisabled()).isTrue();
            return null;
        });
        Platform.runLater(started);
        started.get(15, TimeUnit.SECONDS);
        try {
            assertThat(copied.get(15, TimeUnit.SECONDS)).isTrue();
        } finally {
            var finish = new FutureTask<Void>(() -> {
                preview.get().dispose();
                stage.get().hide();
                return null;
            });
            Platform.runLater(finish);
            finish.get(15, TimeUnit.SECONDS);
        }
    }

    private static void review(StackPane host, String name) throws Exception {
        String dir = System.getProperty("screenmoor.review.dir");
        if (dir == null) return;
        String demo = System.getProperty("screenmoor.demo.image");
        if (demo != null && host.lookup("#demo") == null) {
            ImageView view = new ImageView(new Image(Path.of(demo).toUri().toString()));
            view.setId("demo");
            view.setFitWidth(180);
            view.setPreserveRatio(true);
            view.setMouseTransparent(true);
            host.getChildren().addFirst(view);
        }
        host.setStyle("-fx-background-color: #20232b;");
        host.applyCss(); host.layout();
        WritableImage captured = host.snapshot(new SnapshotParameters(), null);
        BufferedImage pixels = new BufferedImage((int) captured.getWidth(),
                (int) captured.getHeight(), BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < pixels.getHeight(); y++)
            for (int x = 0; x < pixels.getWidth(); x++)
                pixels.setRGB(x, y, captured.getPixelReader().getArgb(x, y));
        Path target = Path.of(dir, name);
        Files.createDirectories(target.getParent());
        javax.imageio.ImageIO.write(pixels, "png", target.toFile());
    }
}
