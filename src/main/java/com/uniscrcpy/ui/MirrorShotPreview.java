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

import static com.uniscrcpy.util.I18n.t;

/** A short lived, user controlled screenshot preview in the viewer corner. */
final class MirrorShotPreview {
    private final StackPane display;
    private final Stage owner;
    private final Path screenshot;
    private final Consumer<String> feedback;
    private final VBox card = new VBox(6);
    private final ImageView thumb = new ImageView();
    private Image thumbnail;
    private final PauseTransition expiry = new PauseTransition(Duration.seconds(12));
    private ScaleTransition scale;
    private FadeTransition fade;

    MirrorShotPreview(StackPane display, Stage owner, Path screenshot, Consumer<String> feedback) {
        this.display = display;
        this.owner = owner;
        this.screenshot = screenshot;
        this.feedback = feedback;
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
        Button copy = new Button(t("mw.shotCopy"));
        copy.setOnAction(e -> copy());
        Button save = new Button(t("mw.shotSave"));
        save.setOnAction(e -> save());
        Button close = new Button("×");
        close.setOnAction(e -> dispose());
        HBox actions = new HBox(4, copy, save, close);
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
        if (!Files.isRegularFile(screenshot)) return;
        Image image = new Image(screenshot.toUri().toString());
        if (image.isError()) { feedback.accept(t("mw.shotCopyFail")); return; }
        var content = new ClipboardContent();
        content.putImage(image);
        if (Clipboard.getSystemClipboard().setContent(content)) {
            feedback.accept(t("mw.shotCopied"));
            collapse();
        }
        else feedback.accept(t("mw.shotCopyFail"));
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
        expiry.stop();
        if (scale != null) scale.stop();
        if (fade != null) fade.stop();
        display.getChildren().remove(card);
        if (thumbnail != null && thumbnail.isBackgroundLoading()) thumbnail.cancel();
        thumb.setImage(null);
        thumbnail = null;
        card.getChildren().clear();
    }
}
