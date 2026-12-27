package com.uniscrcpy.core.control;

import javafx.application.Platform;
import javafx.scene.Scene;
import javafx.scene.image.ImageView;
import javafx.scene.image.WritableImage;
import javafx.scene.layout.StackPane;
import org.junit.jupiter.api.Test;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;

class LocalZoomTest {
    @Test
    void zoomClampsAndResetRestoresOriginalImageCoordinates() throws Exception {
        try {
            Platform.startup(() -> { });
        } catch (IllegalStateException alreadyRunning) {
            // Shared JavaFX toolkit in the test JVM.
        }
        CompletableFuture<Void> result = new CompletableFuture<>();
        Platform.runLater(() -> {
            try {
                ImageView image = new ImageView(new WritableImage(200, 400));
                StackPane holder = new StackPane(image);
                Scene scene = new Scene(holder, 200, 400);
                scene.getRoot().applyCss();
                scene.getRoot().layout();
                LocalZoom zoom = new LocalZoom(image, scene, () -> { });
                zoom.zoom(1.8, 100, 200);
                assertThat(zoom.scale()).isEqualTo(1.8);
                assertThat(image.getScaleX()).isEqualTo(1.8);
                assertThat(holder.getClip()).isNotNull();
                zoom.zoom(10, 100, 200);
                assertThat(zoom.scale()).isEqualTo(3);
                zoom.reset();
                assertThat(zoom.scale()).isEqualTo(1);
                assertThat(image.getScaleX()).isEqualTo(1);
                assertThat(image.getTranslateX()).isZero();
                assertThat(image.getTranslateY()).isZero();
                assertThat(holder.getClip()).isNull();
                result.complete(null);
            } catch (Throwable error) {
                result.completeExceptionally(error);
            }
        });
        result.get(3, TimeUnit.SECONDS);
    }
}
