package com.uniscrcpy.ui;

import javafx.animation.KeyFrame;
import javafx.animation.KeyValue;
import javafx.animation.Timeline;
import javafx.scene.Node;
import javafx.util.Duration;
import javafx.scene.Scene;
import javafx.scene.control.Label;
import javafx.scene.input.DragEvent;
import javafx.scene.input.TransferMode;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.HBox;
import javafx.geometry.Pos;
import javafx.stage.Stage;

import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.function.Supplier;

import static com.uniscrcpy.util.I18n.t;

/** Finder drops into the mirror. The caller owns the transfer and its result. */
final class MirrorFileDrop {
    private static final Set<String> GALLERY_IMAGES = Set.of(
            "png", "jpeg", "jpg", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff", "dng", "avif");

    private final Supplier<BiConsumer<List<Path>, Boolean>> handler;
    private final Consumer<String> feedback;
    private final Scene scene;
    private final StackPane overlayHost;
    final Label dropHint = new Label();
    final HBox imageZones = new HBox(8);
    private final Label downloadZone = new Label();
    private final Label albumZone = new Label();
    private Boolean albumSelected;
    private final Timeline enter = new Timeline();
    private final Timeline move = new Timeline();
    private List<java.io.File> hoveredFiles = List.of();
    private List<Path> hoveredPaths = List.of();

    MirrorFileDrop(Stage stage, Scene scene, StackPane overlayHost,
                   Supplier<BiConsumer<List<Path>, Boolean>> handler,
                   Consumer<String> feedback) {
        this.scene = scene;
        this.overlayHost = overlayHost;
        this.handler = handler;
        this.feedback = feedback;
        if (overlayHost != null) {
            enter.setOnFinished(e -> enter.getKeyFrames().clear());
            move.setOnFinished(e -> move.getKeyFrames().clear());
            dropHint.setMouseTransparent(true);
            dropHint.managedProperty().bind(dropHint.visibleProperty());
            dropHint.setMaxWidth(340);
            dropHint.setWrapText(true);
            dropHint.setAlignment(Pos.CENTER);
            dropHint.setStyle("-fx-background-color: #20232bee; -fx-text-fill: white; "
                    + "-fx-background-radius: 9; -fx-padding: 10 14;");
            dropHint.setVisible(false);
            StackPane.setAlignment(dropHint, Pos.BOTTOM_CENTER);
            StackPane.setMargin(dropHint, new javafx.geometry.Insets(0, 0, 18, 0));
            overlayHost.getChildren().add(dropHint);
            for (Label zone : List.of(downloadZone, albumZone)) {
                zone.setMouseTransparent(true);
                zone.setWrapText(true);
                zone.setAlignment(Pos.CENTER);
                zone.setMaxWidth(Double.MAX_VALUE);
                zone.setMinWidth(0);
                zone.setMinHeight(82);
                HBox.setHgrow(zone, javafx.scene.layout.Priority.ALWAYS);
            }
            imageZones.getChildren().setAll(downloadZone, albumZone);
            imageZones.setMaxWidth(350);
            imageZones.setMaxHeight(82);
            imageZones.setMouseTransparent(true);
            imageZones.managedProperty().bind(imageZones.visibleProperty());
            imageZones.setVisible(false);
            StackPane.setAlignment(imageZones, Pos.BOTTOM_CENTER);
            StackPane.setMargin(imageZones, new javafx.geometry.Insets(0, 12, 18, 12));
            overlayHost.getChildren().add(imageZones);
        }
        scene.addEventFilter(DragEvent.DRAG_OVER, this::over);
        scene.addEventFilter(DragEvent.DRAG_DROPPED, this::drop);
        scene.addEventFilter(DragEvent.DRAG_EXITED, e -> {
            if (e.getSceneX() < 0 || e.getSceneY() < 0 ||
                    e.getSceneX() > scene.getWidth() || e.getSceneY() > scene.getHeight()) hideHint();
        });
    }

    private void over(DragEvent event) {
        if (MirrorShotPreview.contains(event.getGestureSource())) { hideHint(); return; }
        if (handler.get() != null && event.getDragboard().hasFiles()) {
            preview(event.getDragboard().getFiles());
            if (!hoveredPaths.isEmpty()) {
                selectZone(event.getSceneX());
                event.acceptTransferModes(TransferMode.COPY);
                event.consume();
            }
        }
    }

    void preview(List<java.io.File> files) {
        if (files.equals(hoveredFiles)) return;
        hoveredFiles = List.copyOf(files);
        hoveredPaths = accepted(files);
        if (overlayHost != null) {
            boolean images = onlyGalleryImages(hoveredPaths);
            dropHint.setText(hoveredPaths.isEmpty() ? t("mw.dropInvalid") : t("mw.dropDownloadHint"));
            dropHint.setVisible(!images);
            imageZones.setVisible(images);
            appear(images ? imageZones : dropHint);
            if (images) {
                downloadZone.setText(t("mw.dropToDownload"));
                albumZone.setText(t("mw.dropToAlbum"));
                selectZone(0);
            }
        }
    }

    static boolean albumAt(double sceneX, double sceneWidth) {
        return Double.isFinite(sceneX) && Double.isFinite(sceneWidth)
                && sceneWidth > 0 && sceneX >= sceneWidth / 2;
    }

    private void selectZone(double sceneX) {
        if (!imageZones.isVisible()) return;
        boolean album = albumAt(sceneX, scene.getWidth());
        if (albumSelected != null && album == albumSelected) return;
        albumSelected = album;
        downloadZone.setStyle(zoneStyle(!album));
        albumZone.setStyle(zoneStyle(album));
        if (animates()) {
            move.stop();
            move.getKeyFrames().setAll(new KeyFrame(Duration.millis(140),
                    new KeyValue(downloadZone.translateYProperty(), album ? 0 : -4),
                    new KeyValue(albumZone.translateYProperty(), album ? -4 : 0)));
            move.playFromStart();
        }
    }

    private boolean animates() {
        // Finder can own focus throughout a drop.
        return scene.getWindow() != null && scene.getWindow().isShowing()
                && !Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"));
    }

    private void appear(Node hint) {
        if (!animates()) return;
        enter.stop();
        hint.setOpacity(0.3);
        hint.setTranslateY(9);
        enter.getKeyFrames().setAll(new KeyFrame(Duration.millis(160),
                new KeyValue(hint.opacityProperty(), 1), new KeyValue(hint.translateYProperty(), 0)));
        enter.playFromStart();
    }

    private static String zoneStyle(boolean selected) {
        return "-fx-background-color: " + (selected ? "#286596f5" : "#2a3545f5")
                + "; -fx-border-color: " + (selected ? "#85d0ff" : "#67788d")
                + "; -fx-border-width: " + (selected ? "2" : "1")
                + "; -fx-text-fill: " + (selected ? "white" : "#dce6f4")
                + "; -fx-font-size: 12px; -fx-font-weight: 600; -fx-background-radius: 10;"
                + " -fx-border-radius: 10; -fx-padding: 8;";
    }

    private void drop(DragEvent event) {
        if (MirrorShotPreview.contains(event.getGestureSource())) { hideHint(); return; }
        BiConsumer<List<Path>, Boolean> send = handler.get();
        List<Path> paths = send == null ? List.of() : accepted(event.getDragboard().getFiles());
        boolean album = onlyGalleryImages(paths) && albumAt(event.getSceneX(), scene.getWidth());
        hideHint();
        event.consume();
        if (paths.isEmpty()) {
            event.setDropCompleted(false);
            feedback.accept(t("mw.dropInvalid"));
            return;
        }
        try {
            send.accept(paths, album);
            event.setDropCompleted(true);
            feedback.accept(t(album ? "mw.dropAlbum" : "mw.dropDownload", paths.size()));
        } catch (RuntimeException ex) {
            event.setDropCompleted(false);
            feedback.accept(t("mw.dropFailed"));
        }
    }

    private void hideHint() {
        enter.stop();
        move.stop();
        enter.getKeyFrames().clear();
        move.getKeyFrames().clear();
        albumSelected = null;
        for (Node node : List.of(dropHint, imageZones, downloadZone, albumZone)) {
            node.setOpacity(1);
            node.setTranslateY(0);
        }
        hoveredFiles = List.of();
        hoveredPaths = List.of();
        dropHint.setVisible(false);
        imageZones.setVisible(false);
    }

    static List<Path> accepted(List<java.io.File> files) {
        if (files == null || files.isEmpty()) return List.of();
        var paths = new ArrayList<Path>(files.size());
        var seen = new HashSet<Path>();
        for (var file : files) {
            Path path = file.toPath().toAbsolutePath().normalize();
            if (Files.isSymbolicLink(path) ||
                    !(Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)
                            || Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS))) return List.of();
            if (seen.add(path)) paths.add(path);
        }
        return List.copyOf(paths);
    }

    static boolean onlyGalleryImages(List<Path> paths) {
        if (paths.isEmpty()) return false;
        for (var path : paths) {
            if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) return false;
            String name = path.getFileName().toString();
            int dot = name.lastIndexOf('.');
            if (dot < 1 || !GALLERY_IMAGES.contains(name.substring(dot + 1).toLowerCase(Locale.ROOT)))
                return false;
        }
        return true;
    }

    void dispose() {
        hideHint();
        if (overlayHost != null) overlayHost.getChildren().removeAll(dropHint, imageZones);
    }
}
