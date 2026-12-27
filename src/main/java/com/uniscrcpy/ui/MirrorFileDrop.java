package com.uniscrcpy.ui;

import javafx.animation.KeyFrame;
import javafx.animation.KeyValue;
import javafx.animation.Timeline;
import javafx.scene.Node;
import javafx.util.Duration;
import javafx.scene.Scene;
import javafx.scene.control.ContextMenu;
import javafx.scene.control.MenuItem;
import javafx.scene.control.Label;
import javafx.scene.input.DragEvent;
import javafx.scene.input.TransferMode;
import javafx.scene.layout.StackPane;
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
    private final Stage stage;
    private final ContextMenu choice = new ContextMenu();
    private final StackPane overlayHost;
    private final Timeline enter = new Timeline();
    final Label dropHint = new Label();
    private List<java.io.File> hoveredFiles = List.of();
    private List<Path> hoveredPaths = List.of();

    MirrorFileDrop(Stage stage, Scene scene, StackPane overlayHost,
                   Supplier<BiConsumer<List<Path>, Boolean>> handler,
                   Consumer<String> feedback) {
        this.stage = stage;
        this.overlayHost = overlayHost;
        this.handler = handler;
        this.feedback = feedback;
        if (overlayHost != null) {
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
            event.acceptTransferModes(TransferMode.COPY);
            event.consume();
        }
    }

    void preview(List<java.io.File> files) {
        if (files.equals(hoveredFiles)) return;
        hoveredFiles = List.copyOf(files);
        hoveredPaths = accepted(files);
        if (overlayHost != null) {
            dropHint.setText(hoveredPaths.isEmpty() ? t("mw.dropInvalid")
                    : onlyGalleryImages(hoveredPaths) ? t("mw.dropImageHint") : t("mw.dropDownloadHint"));
            dropHint.setVisible(true);
            appear(dropHint);
        }
    }

    private boolean animates() {
        // Finder can own focus throughout a drop.
        return stage != null && stage.isShowing()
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

    private void drop(DragEvent event) {
        if (MirrorShotPreview.contains(event.getGestureSource())) { hideHint(); return; }
        hideHint();
        BiConsumer<List<Path>, Boolean> send = handler.get();
        List<Path> paths = send == null ? List.of() : accepted(event.getDragboard().getFiles());
        event.setDropCompleted(!paths.isEmpty());
        event.consume();
        if (paths.isEmpty()) {
            feedback.accept(t("mw.dropInvalid"));
            return;
        }
        if (!onlyGalleryImages(paths)) {
            send.accept(paths, false);
            feedback.accept(t("mw.dropDownload", paths.size()));
            return;
        }
        choice.hide();
        var download = new MenuItem(t("mw.dropToDownload"));
        download.setOnAction(e -> {
            send.accept(paths, false);
            feedback.accept(t("mw.dropDownload", paths.size()));
        });
        var album = new MenuItem(t("mw.dropToAlbum"));
        album.setOnAction(e -> {
            send.accept(paths, true);
            feedback.accept(t("mw.dropAlbum", paths.size()));
        });
        choice.getItems().setAll(download, album);
        choice.show(stage, event.getScreenX(), event.getScreenY());
    }

    private void hideHint() {
        enter.stop();
        enter.getKeyFrames().clear();
        dropHint.setOpacity(1);
        dropHint.setTranslateY(0);
        hoveredFiles = List.of();
        hoveredPaths = List.of();
        dropHint.setVisible(false);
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
        choice.hide();
        hideHint();
        if (overlayHost != null) overlayHost.getChildren().remove(dropHint);
    }
}
