package com.uniscrcpy.ui;

import javafx.animation.KeyFrame;
import javafx.animation.KeyValue;
import javafx.animation.Timeline;
import javafx.css.PseudoClass;
import javafx.event.EventHandler;
import javafx.geometry.Insets;
import javafx.scene.Node;
import javafx.util.Duration;
import javafx.scene.Scene;
import javafx.scene.control.ContentDisplay;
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
    private static final PseudoClass SELECTED = PseudoClass.getPseudoClass("selected");
    private static final PseudoClass INVALID = PseudoClass.getPseudoClass("invalid");
    private static final String DOWNLOAD = "M2 8V5Q2 3 4 3H9L12 6H21Q23 6 23 8V19Q23 21 21 21H4Q2 21 2 19Z "
            + "M12.5 9V17M9 13.5L12.5 17L16 13.5";
    private static final String ALBUM = "M6 8Q6 6 8 6H21Q23 6 23 8V19Q23 21 21 21H8Q6 21 6 19Z "
            + "M2 17V5Q2 2 5 2H18M6 17L11 12L15 16L18 13L23 18M17.5 9.5H18";
    private static final Set<String> GALLERY_IMAGES = Set.of(
            "png", "jpeg", "jpg", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff", "dng", "avif");

    private final Supplier<BiConsumer<List<Path>, Boolean>> handler;
    private final Consumer<String> feedback;
    private final Scene scene;
    private final StackPane overlayHost;
    final Label dropHint = new Label();
    final HBox imageZones = new HBox(5);
    private final Label downloadZone = new Label();
    private final Label albumZone = new Label();
    private Boolean albumSelected;
    private final Timeline enter = new Timeline();
    private final Timeline move = new Timeline();
    private List<java.io.File> hoveredFiles = List.of();
    private List<Path> hoveredPaths = List.of();
    private final EventHandler<DragEvent> overFilter = this::over;
    private final EventHandler<DragEvent> dropFilter = this::drop;
    private final EventHandler<DragEvent> exitFilter = this::exit;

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
            dropHint.getStyleClass().add("drop-hint");
            dropHint.setGraphic(ScreenMoorMirror.glyph("M7 1V10M3 6L7 10L11 6M1 10V14H13V10"));
            dropHint.setVisible(false);
            StackPane.setAlignment(dropHint, Pos.BOTTOM_CENTER);
            StackPane.setMargin(dropHint, new Insets(0, 12, 16, 12));
            overlayHost.getChildren().add(dropHint);
            downloadZone.setGraphic(ScreenMoorMirror.glyph(DOWNLOAD));
            albumZone.setGraphic(ScreenMoorMirror.glyph(ALBUM));
            for (Label zone : List.of(downloadZone, albumZone)) {
                zone.getStyleClass().add("drop-zone");
                zone.setContentDisplay(ContentDisplay.TOP);
                zone.setAlignment(Pos.CENTER);
                zone.setMaxSize(Double.MAX_VALUE, Double.MAX_VALUE);
                zone.setMinWidth(0);
                // Equal widths keep the visible boundary at the actual drop midpoint.
                zone.setPrefWidth(0);
                HBox.setHgrow(zone, javafx.scene.layout.Priority.ALWAYS);
            }
            imageZones.getStyleClass().add("image-zones");
            imageZones.widthProperty().addListener((o, old, width) -> updateLabels());
            imageZones.getChildren().setAll(downloadZone, albumZone);
            imageZones.setMaxSize(340, 82);
            imageZones.setMouseTransparent(true);
            imageZones.managedProperty().bind(imageZones.visibleProperty());
            imageZones.setVisible(false);
            StackPane.setAlignment(imageZones, Pos.BOTTOM_CENTER);
            StackPane.setMargin(imageZones, new Insets(0, 12, 16, 12));
            overlayHost.getChildren().add(imageZones);
        }
        scene.addEventFilter(DragEvent.DRAG_OVER, overFilter);
        scene.addEventFilter(DragEvent.DRAG_DROPPED, dropFilter);
        scene.addEventFilter(DragEvent.DRAG_EXITED, exitFilter);
    }

    private void exit(DragEvent e) {
        if (e.getSceneX() < 0 || e.getSceneY() < 0 ||
                e.getSceneX() > scene.getWidth() || e.getSceneY() > scene.getHeight()) hideHint();
    }

    private void updateLabels() {
        boolean compact = imageZones.getWidth() > 0 && imageZones.getWidth() < 252;
        downloadZone.setText(t(compact ? "mw.dropDownloadsShort" : "mw.dropToDownload"));
        albumZone.setText(t(compact ? "mw.dropAlbumShort" : "mw.dropToAlbum"));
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
            dropHint.pseudoClassStateChanged(INVALID, hoveredPaths.isEmpty());
            dropHint.setContentDisplay(hoveredPaths.isEmpty() ? ContentDisplay.TEXT_ONLY : ContentDisplay.LEFT);
            dropHint.setVisible(!images);
            imageZones.setVisible(images);
            appear(images ? imageZones : dropHint);
            if (images) {
                updateLabels();
                selectZone(0);
            }
        }
    }

    static boolean albumAt(double sceneX, double sceneWidth) {
        return Double.isFinite(sceneX) && Double.isFinite(sceneWidth)
                && sceneWidth > 0 && sceneX >= sceneWidth / 2;
    }

    void selectZone(double sceneX) {
        if (!imageZones.isVisible()) return;
        boolean album = albumAt(sceneX, scene.getWidth());
        if (albumSelected != null && album == albumSelected) return;
        albumSelected = album;
        downloadZone.pseudoClassStateChanged(SELECTED, !album);
        albumZone.pseudoClassStateChanged(SELECTED, album);
        if (animates()) {
            move.stop();
            move.getKeyFrames().setAll(new KeyFrame(Duration.millis(140),
                    new KeyValue(downloadZone.getGraphic().translateYProperty(), album ? 0 : -2),
                    new KeyValue(albumZone.getGraphic().translateYProperty(), album ? -2 : 0)));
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
        for (Node node : List.of(dropHint, imageZones)) {
            node.setOpacity(1);
            node.setTranslateY(0);
        }
        if (overlayHost != null) {
            downloadZone.getGraphic().setTranslateY(0);
            albumZone.getGraphic().setTranslateY(0);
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
        scene.removeEventFilter(DragEvent.DRAG_OVER, overFilter);
        scene.removeEventFilter(DragEvent.DRAG_DROPPED, dropFilter);
        scene.removeEventFilter(DragEvent.DRAG_EXITED, exitFilter);
        hideHint();
        if (overlayHost != null) overlayHost.getChildren().removeAll(dropHint, imageZones);
    }
}
