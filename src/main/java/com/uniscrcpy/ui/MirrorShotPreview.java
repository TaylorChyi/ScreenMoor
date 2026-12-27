package com.uniscrcpy.ui;

import javafx.animation.PauseTransition;
import javafx.animation.FadeTransition;
import javafx.animation.ScaleTransition;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.Node;
import javafx.scene.input.Clipboard;
import javafx.scene.input.ClipboardContent;
import javafx.scene.input.TransferMode;
import javafx.scene.layout.HBox;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;
import javafx.stage.FileChooser;
import javafx.stage.Stage;
import javafx.util.Duration;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.FileAlreadyExistsException;
import java.util.List;
import java.util.function.Consumer;
import java.util.function.Function;

import static com.uniscrcpy.util.I18n.t;

/** A short lived, user controlled screenshot preview in the viewer corner. */
final class MirrorShotPreview {
    private final StackPane display;
    private final Stage owner;
    private final Path screenshot;
    private final Consumer<String> feedback;
    private final Function<Image, Boolean> clipboardWriter;
    private final VBox card = new VBox(6);
    private final ImageView thumb = new ImageView();
    private Image thumbnail;
    private Image copyImage;
    private Button copyButton;
    private boolean copying;
    private boolean disposed;
    private final PauseTransition expiry = new PauseTransition(Duration.seconds(12));
    private ScaleTransition scale;
    private FadeTransition fade;

    MirrorShotPreview(StackPane display, Stage owner, Path screenshot, Consumer<String> feedback) {
        this(display, owner, screenshot, feedback, image -> {
            var content = new ClipboardContent();
            content.putImage(image);
            return Clipboard.getSystemClipboard().setContent(content);
        });
    }

    MirrorShotPreview(StackPane display, Stage owner, Path screenshot, Consumer<String> feedback,
                      Function<Image, Boolean> clipboardWriter) {
        this.display = display;
        this.owner = owner;
        this.screenshot = screenshot;
        this.feedback = feedback;
        this.clipboardWriter = clipboardWriter;
        if (!Files.isRegularFile(screenshot)) return;
        thumbnail = new Image(screenshot.toUri().toString(), 120, 120, true, true, true);
        thumb.setImage(thumbnail);
        thumb.setFitWidth(120);
        thumb.setFitHeight(120);
        thumb.setPreserveRatio(true);
        thumb.setOnDragDetected(e -> {
            var board = thumb.startDragAndDrop(TransferMode.COPY);
            var content = new ClipboardContent();
            content.putFiles(List.of(screenshot.toFile()));
            board.setContent(content);
            e.consume();
        });
        copyButton = new Button(t("mw.shotCopy"));
        copyButton.setOnAction(e -> copy());
        Button save = new Button(t("mw.shotSave"));
        save.setOnAction(e -> save());
        Button close = new Button("×");
        close.setOnAction(e -> dispose());
        HBox actions = new HBox(4, copyButton, save, close);
        actions.setAlignment(Pos.CENTER);
        card.getChildren().setAll(thumb, actions);
        card.getProperties().put("screenmoor.shotPreview", Boolean.TRUE);
        card.setAlignment(Pos.CENTER);
        card.setMaxSize(150, 165);
        card.setStyle("-fx-padding: 8; -fx-background-color: #20232be8; "
                + "-fx-background-radius: 10; -fx-effect: dropshadow(gaussian, #0009, 12, 0, 0, 3);");
        StackPane.setAlignment(card, Pos.BOTTOM_RIGHT);
        StackPane.setMargin(card, new javafx.geometry.Insets(0, 12, 12, 0));
        display.getChildren().add(card);
        if (motionAllowed()) {
            card.setScaleX(0.78);
            card.setScaleY(0.78);
            card.setOpacity(0);
            scale = new ScaleTransition(Duration.millis(220), card);
            scale.setToX(1);
            scale.setToY(1);
            fade = new FadeTransition(Duration.millis(220), card);
            fade.setToValue(1);
            scale.play();
            fade.play();
        }
        expiry.setOnFinished(e -> dispose());
        expiry.play();
    }

    static boolean contains(Object target) {
        if (!(target instanceof Node node)) return false;
        while (node != null) {
            if (Boolean.TRUE.equals(node.getProperties().get("screenmoor.shotPreview"))) return true;
            node = node.getParent();
        }
        return false;
    }

    private void copy() {
        if (disposed || copying || !Files.isRegularFile(screenshot)) return;
        copying = true;
        expiry.stop();
        copyButton.setDisable(true);
        copyButton.setText(t("mw.shotCopying"));
        Image pending = new Image(screenshot.toUri().toString(), true);
        copyImage = pending;
        if (pending.isError() || pending.getProgress() >= 1) {
            finishCopy(pending);
            return;
        }
        pending.progressProperty().addListener((o, old, progress) -> {
            if (progress.doubleValue() >= 1) finishCopy(pending);
        });
        pending.errorProperty().addListener((o, old, error) -> {
            if (error) finishCopy(pending);
        });
    }

    private void finishCopy(Image image) {
        if (disposed || !copying || image == null || image != copyImage) return;
        copying = false;
        copyButton.setDisable(false);
        copyButton.setText(t("mw.shotCopy"));
        if (image.isError()) {
            copyImage = null;
            feedback.accept(t("mw.shotCopyFail"));
            expiry.playFromStart();
            return;
        }
        try {
            boolean copied = clipboardWriter.apply(image);
            feedback.accept(t(copied ? "mw.shotCopied" : "mw.shotCopyFail"));
            if (copied) {
                copyImage = null;
                collapse();
                return;
            }
        } catch (RuntimeException ex) {
            feedback.accept(t("mw.shotCopyFail"));
        }
        copyImage = null;
        if (!disposed) expiry.playFromStart();
    }

    private boolean motionAllowed() {
        return owner.isShowing() && owner.isFocused()
                && !Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"));
    }

    private void collapse() {
        if (!motionAllowed()) { dispose(); return; }
        card.setDisable(true);
        if (scale != null) scale.stop();
        if (fade != null) fade.stop();
        scale = new ScaleTransition(Duration.millis(150), card);
        scale.setToX(0.72);
        scale.setToY(0.72);
        fade = new FadeTransition(Duration.millis(150), card);
        fade.setToValue(0);
        fade.setOnFinished(e -> dispose());
        scale.play();
        fade.play();
    }

    private void save() {
        if (!Files.isRegularFile(screenshot)) return;
        FileChooser chooser = new FileChooser();
        chooser.setTitle(t("mw.shotSave"));
        chooser.setInitialFileName(screenshot.getFileName().toString());
        chooser.getExtensionFilters().add(new FileChooser.ExtensionFilter("PNG", "*.png"));
        var selected = chooser.showSaveDialog(owner);
        if (selected == null) return;
        try {
            if (!screenshot.equals(selected.toPath())) {
                Files.copy(screenshot, selected.toPath());
            }
            feedback.accept(t("mw.shotSavedShort"));
        } catch (FileAlreadyExistsException ex) {
            feedback.accept(t("mw.shotChooseAnotherName"));
        } catch (IOException ex) {
            feedback.accept(t("mw.shotSaveFail"));
        }
    }

    void dispose() {
        if (disposed) return;
        disposed = true;
        expiry.stop();
        if (scale != null) scale.stop();
        if (fade != null) fade.stop();
        display.getChildren().remove(card);
        if (thumbnail != null && thumbnail.isBackgroundLoading()) thumbnail.cancel();
        if (copyImage != null && copyImage.isBackgroundLoading()) copyImage.cancel();
        thumb.setImage(null);
        thumbnail = null;
        copyImage = null;
        card.getChildren().clear();
    }
}
