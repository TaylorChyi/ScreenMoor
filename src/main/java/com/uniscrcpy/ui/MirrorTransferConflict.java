package com.uniscrcpy.ui;

import javafx.css.PseudoClass;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.control.CheckBox;
import javafx.scene.control.Label;
import javafx.scene.control.OverrunStyle;
import javafx.scene.control.ScrollPane;
import javafx.scene.control.TextField;
import javafx.scene.control.Tooltip;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyEvent;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.Region;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;
import javafx.scene.shape.SVGPath;

import java.util.function.BiConsumer;
import java.util.function.Consumer;

import static com.uniscrcpy.util.I18n.t;

/** One pending transfer decision, owned by the Swift transfer queue. */
final class MirrorTransferConflict {
    private final StackPane host;
    private final Consumer<String> feedback;
    private final Region shade = new Region();
    private ScrollPane sheet;
    private BiConsumer<String, Boolean> reply;
    private long token;

    MirrorTransferConflict(StackPane host, Consumer<String> feedback) {
        this.host = host;
        this.feedback = feedback;
        shade.getStyleClass().add("conflict-shade");
    }

    void show(long token, String name, boolean multiple, BiConsumer<String, Boolean> reply) {
        dispose();
        this.token = token;
        this.reply = reply;
        var content = new VBox(14);
        content.getStyleClass().add("conflict-content");
        // Keep all actions reachable even in a short landscape or miniature mirror.
        var panel = new ScrollPane(content) {
            @Override protected double computePrefHeight(double width) {
                return content.prefHeight(width) + snappedTopInset() + snappedBottomInset();
            }
        };
        panel.getStyleClass().add("conflict-sheet");
        panel.setFitToWidth(true);
        panel.setMinSize(0, 0);
        panel.setMaxSize(340, Region.USE_PREF_SIZE);
        panel.setHbarPolicy(ScrollPane.ScrollBarPolicy.NEVER);
        panel.setFocusTraversable(false);
        StackPane.setMargin(panel, new Insets(10, 12, 10, 12));
        sheet = panel;

        var glyph = new SVGPath();
        glyph.setContent("M7 7V4Q7 2 9 2H19L25 8V21Q25 23 23 23H20 M19 2V8H25 "
                + "M4 8H13L19 14V27Q19 29 17 29H4Q2 29 2 27V10Q2 8 4 8Z M13 8V14H19 M6 18H15 M6 22H12");
        glyph.getStyleClass().add("glyph");
        var title = new Label(t("mw.conflictTitle"));
        title.getStyleClass().add("conflict-title");
        var file = new Label(name);
        file.getStyleClass().add("conflict-file");
        file.setTextOverrun(OverrunStyle.CENTER_ELLIPSIS);
        file.setTooltip(new Tooltip(name));
        file.setMinWidth(0);
        var captions = new VBox(2, title, file);
        captions.setMinWidth(0);
        HBox.setHgrow(captions, Priority.ALWAYS);
        var header = new HBox(12, glyph, captions);
        header.setAlignment(Pos.CENTER_LEFT);

        var all = new CheckBox(t("mw.conflictAll"));
        all.setVisible(multiple);
        all.setManaged(multiple);
        var skip = button("Skip", "secondary", () -> answer(token, "skip", all.isSelected()));
        var keep = button("Keep", "primary", () -> answer(token, "keep", all.isSelected()));
        var saveAs = button("Rename", "secondary");
        saveAs.disableProperty().bind(all.selectedProperty());
        var actions = new HBox(6, skip, saveAs, keep);
        var stop = button("Stop", "stop", () -> answer(token, "stop", false));
        var later = button("Later", "later", () -> {
            if (sheet != panel) return;
            dispose();
            feedback.accept(t("mw.conflictInWorkspace"));
        });
        var footer = new HBox(6, stop, spacer(), later);
        footer.getStyleClass().add("conflict-footer");
        var options = new VBox(12, all, actions, footer);
        options.getStyleClass().add("conflict-options");
        content.getChildren().addAll(header, options);

        var field = new TextField();
        field.setPromptText(t("mw.conflictNewName"));
        field.setAccessibleText(field.getPromptText());
        var error = new Label();
        error.getStyleClass().add("conflict-error");
        error.setWrapText(true);
        error.managedProperty().bind(error.visibleProperty());
        var cancel = button("Cancel", "secondary", () -> {
            content.getChildren().setAll(header, options);
            panel.setVvalue(0);
            saveAs.requestFocus();
        });
        var save = button("Save", "primary", () -> {
            String value = field.getText().strip();
            if (!value.equals(name) && validName(value)) answer(token, "name:" + value, false);
        });
        var editor = new VBox(8, field, error, new HBox(6, cancel, save));
        editor.getStyleClass().add("conflict-editor");
        field.setOnAction(event -> save.fire());
        field.textProperty().addListener((o, previous, text) -> {
            String value = text.strip();
            boolean same = value.equals(name);
            boolean invalid = same || !validName(value);
            save.setDisable(invalid);
            error.setText(t(same ? "mw.conflictSameName" : "mw.conflictInvalidName"));
            error.setVisible(invalid && !value.isEmpty());
            field.pseudoClassStateChanged(PseudoClass.getPseudoClass("invalid"), error.isVisible());
        });
        saveAs.setOnAction(event -> {
            if (sheet != panel) return;
            int dot = name.lastIndexOf('.');
            int end = dot > 0 && dot < name.length() - 1 ? dot : name.length();
            field.setText(name.substring(0, end) + " 2" + name.substring(end));
            content.getChildren().setAll(header, editor);
            panel.setVvalue(0);
            field.requestFocus();
            field.selectRange(0, end + 2);
        });
        panel.addEventFilter(KeyEvent.KEY_PRESSED, event -> {
            if (event.getCode() != KeyCode.ESCAPE) return;
            event.consume();
            if (editor.getParent() != null) cancel.fire();
            else later.fire();
        });

        // Compact widths use the same controls in a single column, without shrinking their labels.
        panel.widthProperty().addListener((o, old, width) -> {
            boolean narrow = width.doubleValue() < 248;
            if (narrow == (actions.getParent() == null)) return;
            glyph.setManaged(!narrow);
            glyph.setVisible(!narrow);
            title.setText(t(narrow ? "mw.conflictCompact" : "mw.conflictTitle"));
            all.setText(t(narrow ? "mw.conflictAllCompact" : "mw.conflictAll"));
            panel.pseudoClassStateChanged(PseudoClass.getPseudoClass("narrow"), narrow);
            if (narrow) {
                actions.getChildren().clear();
                footer.getChildren().clear();
                options.getChildren().setAll(all, keep, skip, saveAs, later, stop);
            } else {
                options.getChildren().setAll(all, actions, footer);
                actions.getChildren().setAll(skip, saveAs, keep);
                footer.getChildren().setAll(stop, spacer(), later);
            }
        });
        host.getChildren().addAll(shade, panel);
        panel.requestFocus();
    }

    private static Region spacer() {
        var space = new Region();
        HBox.setHgrow(space, Priority.ALWAYS);
        return space;
    }

    private static Button button(String key, String kind, Runnable action) {
        var button = button(key, kind);
        button.setOnAction(e -> action.run());
        return button;
    }

    private static Button button(String key, String kind) {
        var button = new Button(t("mw.conflict" + key));
        button.setId("conflict" + key);
        button.getStyleClass().add(kind);
        button.setMaxWidth(Double.MAX_VALUE);
        if (kind.equals("primary") || kind.equals("secondary")) HBox.setHgrow(button, Priority.ALWAYS);
        return button;
    }

    static boolean validName(String name) {
        return name != null && !name.isBlank() && !name.startsWith(".")
                && name.getBytes(java.nio.charset.StandardCharsets.UTF_8).length <= 255
                && !name.contains("/") && !name.contains("\\") && !name.contains(":")
                && name.codePoints().noneMatch(Character::isISOControl);
    }

    private void answer(long expectedToken, String decision, boolean applyAll) {
        if (expectedToken != token || reply == null) return;
        BiConsumer<String, Boolean> callback = reply;
        dispose();
        callback.accept(decision, applyAll);
    }

    void clear(long token) {
        if (this.token == token) dispose();
    }

    void dispose() {
        if (sheet == null) return;
        reply = null;
        host.getChildren().removeAll(shade, sheet);
        sheet = null;
    }

    boolean isShowing() { return sheet != null; }
}
