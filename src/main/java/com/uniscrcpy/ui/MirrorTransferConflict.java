package com.uniscrcpy.ui;

import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.CheckBox;
import javafx.scene.control.Label;
import javafx.scene.control.TextField;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Region;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;

import java.util.function.BiConsumer;
import java.util.function.Consumer;

import static com.uniscrcpy.util.I18n.t;

/** One pending transfer decision, owned by the Swift transfer queue. */
final class MirrorTransferConflict {
    private final StackPane host;
    private final Consumer<String> feedback;
    private final VBox card = new VBox(9);
    private final Region shade = new Region();
    private BiConsumer<String, Boolean> reply;
    private long token;
    private boolean answered;

    MirrorTransferConflict(StackPane host, Consumer<String> feedback) {
        this.host = host;
        this.feedback = feedback;
        shade.setStyle("-fx-background-color: #090d16a8;");
        shade.setMaxSize(Double.MAX_VALUE, Double.MAX_VALUE);
        card.getProperties().put("screenmoor.transferConflict", Boolean.TRUE);
        card.setAlignment(Pos.CENTER_LEFT);
        card.setMaxSize(330, Region.USE_PREF_SIZE);
        card.setPadding(new Insets(15));
        card.setStyle("-fx-background-color: #202a3af8; -fx-background-radius: 16; "
                + "-fx-border-color: #4b5d76; -fx-border-width: 1; -fx-border-radius: 16; "
                + "-fx-effect: dropshadow(gaussian, #000a, 18, 0, 0, 5);");
        StackPane.setAlignment(card, Pos.CENTER);
    }

    void show(long token, String name, boolean multiple, BiConsumer<String, Boolean> reply) {
        clear(this.token);
        this.token = token;
        this.reply = reply;
        this.answered = false;
        Label title = new Label(t("mw.conflictTitle"));
        title.setWrapText(true);
        title.setStyle("-fx-font-size: 15px; -fx-font-weight: bold; -fx-text-fill: white;");
        Label detail = new Label(t("mw.conflictDetail", name == null ? "" : name));
        detail.setMaxHeight(42);
        detail.setWrapText(true);
        detail.setStyle("-fx-text-fill: #d7dce7;");
        CheckBox all = new CheckBox(t("mw.conflictAll"));
        all.setVisible(multiple);
        all.setManaged(multiple);
        all.setStyle("-fx-text-fill: #cbd7e8; -fx-font-size: 11px;");
        TextField rename = new TextField();
        rename.setMinWidth(0);
        rename.setPromptText(t("mw.conflictNewName"));
        rename.setStyle("-fx-background-color: #121a27; -fx-text-fill: white; "
                + "-fx-prompt-text-fill: #9cabbe; -fx-border-color: #53657a; "
                + "-fx-border-width: 1; -fx-border-radius: 8; -fx-background-radius: 8; "
                + "-fx-padding: 8 10;");
        Label renameHint = new Label(t("mw.conflictRenameHint"));
        renameHint.setWrapText(true);
        renameHint.setStyle("-fx-text-fill: #aebed0; -fx-font-size: 10px;");
        Button skip = button("mw.conflictSkip", "quiet", () -> answer(token, "skip", all.isSelected()));
        Button keep = button("mw.conflictKeep", "primary", () -> answer(token, "keep", all.isSelected()));
        Button renamed = button("mw.conflictRename", "secondary", () -> {
            String value = rename.getText().trim();
            if (!value.equals(name) && validName(value)) answer(token, "name:" + value, false);
        });
        renamed.setDisable(true);
        rename.setOnAction(event -> renamed.fire());
        rename.textProperty().addListener((o, old, value) -> {
            boolean valid = value != null && !value.trim().equals(name) && validName(value.trim());
            renamed.setDisable(!valid);
            renameHint.setText(value == null || value.isBlank()
                    ? t("mw.conflictRenameHint") : valid ? "" : t("mw.conflictInvalidName"));
            renameHint.setStyle("-fx-font-size: 10px; -fx-text-fill: "
                    + (value != null && !value.isBlank() && !valid ? "#ffb7a8" : "#aebed0") + ";");
        });
        Button stop = button("mw.conflictStop", "danger", () -> answer(token, "stop", false));
        Button dismiss = button("mw.conflictLater", "quiet", () -> { if (this.token == token) dismiss(true); });
        HBox actions = new HBox(7, skip, keep, renamed);
        HBox secondary = new HBox(7, stop, dismiss);
        card.getChildren().setAll(title, detail, all, rename, renameHint, actions, secondary);
        if (!host.getChildren().contains(card)) host.getChildren().addAll(shade, card);
    }

    private Button button(String key, String kind, Runnable action) {
        Button result = new Button(t(key));
        result.setOnAction(e -> action.run());
        result.setMinWidth(0);
        result.setStyle(switch (kind) {
            case "primary" -> buttonStyle("#337fbb", "#7fc7fa", "white");
            case "danger" -> buttonStyle("#3a2630", "#a36d78", "#ffccd0");
            case "secondary" -> buttonStyle("#283b51", "#6689ab", "#e9f4ff");
            default -> buttonStyle("#2b3544", "#55677d", "#d7e2f0");
        });
        return result;
    }

    private static String buttonStyle(String fill, String border, String text) {
        return "-fx-background-color: " + fill + "; -fx-border-color: " + border
                + "; -fx-text-fill: " + text + "; -fx-background-radius: 8; -fx-border-radius: 8;"
                + " -fx-border-width: 1; -fx-padding: 6 10; -fx-font-size: 11px; -fx-cursor: hand;";
    }

    static boolean validName(String name) {
        return name != null && !name.isBlank() && !name.startsWith(".")
                && name.getBytes(java.nio.charset.StandardCharsets.UTF_8).length <= 255
                && !name.contains("/") && !name.contains("\\") && !name.contains(":")
                && name.codePoints().noneMatch(Character::isISOControl);
    }

    private void answer(long expectedToken, String decision, boolean applyAll) {
        if (expectedToken != token || answered || reply == null) return;
        answered = true;
        BiConsumer<String, Boolean> callback = reply;
        reply = null;
        host.getChildren().removeAll(shade, card);
        card.getChildren().clear();
        callback.accept(decision, applyAll);
    }

    private void dismiss(boolean user) {
        if (answered) return;
        answered = true;
        reply = null;
        host.getChildren().removeAll(shade, card);
        card.getChildren().clear();
        if (user) feedback.accept(t("mw.conflictInWorkspace"));
    }

    void clear(long token) {
        if (this.token != token) return;
        dismiss(false);
    }

    void dispose() { dismiss(false); }

    boolean isShowing() { return host.getChildren().contains(card); }
}
