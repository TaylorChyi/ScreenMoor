package com.uniscrcpy.ui;

import javafx.animation.PauseTransition;
import javafx.beans.InvalidationListener;
import javafx.css.PseudoClass;
import javafx.scene.Cursor;
import javafx.scene.Scene;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyCodeCombination;
import javafx.scene.input.KeyCombination;
import javafx.scene.input.MouseButton;
import javafx.scene.input.MouseEvent;
import javafx.scene.paint.Color;
import javafx.scene.shape.Rectangle;
import javafx.stage.StageStyle;
import javafx.stage.Popup;
import javafx.stage.Window;
import javafx.geometry.Pos;
import javafx.geometry.Side;
import javafx.scene.control.*;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.layout.*;
import javafx.scene.shape.Circle;
import javafx.scene.shape.SVGPath;
import javafx.stage.Screen;
import javafx.stage.Stage;
import javafx.util.Duration;

import java.util.List;

import static com.uniscrcpy.util.I18n.t;

/** ScreenMoor's USB viewer. All pointer coordinates stay local to the unpadded image. */
final class ScreenMoorMirror extends VBox {
    private static final int HOT_EDGE = 18;
    private static final int STRIP_HEIGHT = 64;
    private final StackPane strip = new StackPane();
    private final Popup toolbar = new Popup();
    private final PauseTransition dismiss = new PauseTransition(Duration.millis(500));
    private final InvalidationListener moved = ignored -> hideToolbar();
    private Window owner;
    private boolean overStrip;
    private boolean atTop;
    private static final PseudoClass DARK = PseudoClass.getPseudoClass("dark");
    static final String STYLE = ScreenMoorMirror.class.getResource("/css/screenmoor-mirror.css").toExternalForm();
    private static final String BACK = "M13 3 L6 10 L13 17";
    private static final String HOME = "M2 9 L10 2 L18 9 V16 Q18 18 16 18 H12 V12 H8 V18 H4 Q2 18 2 16 Z";
    private static final String RECENT = "M3 12 V4 Q3 2 5 2 H14 M8 6 H17 Q19 6 19 8 V16 Q19 18 17 18 H8 Q6 18 6 16 V8 Q6 6 8 6Z";
    private static final String PIN = "M5 2 H15 L13 4 V9 L16 12 V13 H4 V12 L7 9 V4 Z M10 13 V18";
    private static final String CAMERA = "M3 6 H6 L8 3 H12 L14 6 H17 Q19 6 19 8 V15 Q19 17 17 17 H3 Q1 17 1 15 V8 Q1 6 3 6 Z M13.5 11 A3.5 3.5 0 1 1 6.5 11 A3.5 3.5 0 1 1 13.5 11 Z";
    private static final String ROTATE = "M3 8 A7.5 7.5 0 1 1 4 15 M3 3 V8 H8";
    private static final String PASTE = "M7 4 H5 Q3 4 3 6 V16 Q3 18 5 18 H15 Q17 18 17 16 V6 Q17 4 15 4 H13 M7 2 H13 V6 H7 Z M7 10 H13 M7 14 H11";
    private static final String MORE = "M3 10 h0.1 M10 10 h0.1 M17 10 h0.1";

    final StackPane display = new StackPane();
    private final Label connection = new Label();
    private final Label title = new Label();
    private final Label hint = new Label();
    private final ImageView mark = new ImageView();
    private final VBox placeholder = new VBox(8, mark, title, hint);
    private final Label toast = new Label();
    private final PauseTransition timeout = new PauseTransition(Duration.seconds(3));
    private final ContextMenu menu = new ContextMenu();
    private final Label statistics = new Label(t("mirror.waiting"));
    private final Tooltip stateTip = new Tooltip();
    private final HBox controls = new HBox(4);
    private final Button more;
    private final Button pin;
    private final Button rotate;
    private final Button paste;
    private final List<Runnable> toolLabels = new java.util.ArrayList<>();
    private final SideToolbar.Actions actions;
    private final List<SideToolbar.MenuEntry> entries;

    ScreenMoorMirror(ImageView image, SideToolbar.Actions actions, List<SideToolbar.MenuEntry> entries, boolean dark) {
        this.actions = actions;
        this.entries = entries;
        getStylesheets().add(STYLE);
        getStyleClass().add("mirror");
        display.getStyleClass().add("video");
        display.setMinSize(0, 0);
        display.setPrefSize(0, 0);
        setVgrow(display, Priority.ALWAYS);
        image.setPreserveRatio(true);
        image.fitWidthProperty().bind(display.widthProperty());
        image.fitHeightProperty().bind(display.heightProperty());
        // Clip the actual frame, including when the viewport is temporarily wider.
        var corners = new Rectangle();
        corners.setArcWidth(32);
        corners.setArcHeight(32);
        image.layoutBoundsProperty().addListener((o, old, bounds) -> {
            corners.setWidth(bounds.getWidth());
            corners.setHeight(bounds.getHeight());
        });
        image.setClip(corners);
        image.imageProperty().addListener((o, old, frame) -> {
            if (frame != null) videoReady();
        });
        mark.setFitWidth(72);
        mark.setPreserveRatio(true);
        VBox.setMargin(mark, new javafx.geometry.Insets(0, 0, 10, 0));
        placeholder.setAlignment(Pos.CENTER);
        placeholder.getStyleClass().add("waiting");
        title.getStyleClass().add("heading");
        hint.getStyleClass().add("hint");
        toast.getStyleClass().add("notice");
        toast.setVisible(false);
        toast.setMouseTransparent(true);
        toast.maxWidthProperty().bind(display.widthProperty().subtract(24));
        toast.setWrapText(true);
        StackPane.setAlignment(toast, Pos.BOTTOM_CENTER);
        StackPane.setMargin(toast, new javafx.geometry.Insets(0, 0, 14, 0));
        timeout.setOnFinished(e -> toast.setVisible(false));
        display.getChildren().addAll(image, placeholder, toast);

        connection.setGraphic(new Circle(3.5));
        connection.setGraphicTextGap(7);
        connection.setTooltip(stateTip);
        connection.getStyleClass().add("connection");
        // The floating control layer stays compact at every phone width. The
        // detailed state remains available through the tooltip/accessibility label.
        connection.setContentDisplay(ContentDisplay.GRAPHIC_ONLY);
        more = tool("mirror.more", MORE, this::toggleMenu);
        more.setId("more");
        controls.setAlignment(Pos.CENTER);
        controls.getChildren().addAll(tool("st.back", BACK, actions.onBack()),
                tool("st.home", HOME, actions.onHome()), tool("st.recent", RECENT, actions.onRecent()));
        var divider = new Region();
        divider.getStyleClass().add("tool-divider");
        pin = tool("mirror.pin", PIN, actions.onToggleTop());
        pin.setId("pin");
        var shot = tool("st.shot", CAMERA, actions.onScreenshot());
        rotate = tool("st.rotate", ROTATE, actions.onRotate());
        paste = tool("mirror.paste", PASTE, actions.onPaste());
        for (var button : List.of(shot, rotate, paste)) {
            button.disableProperty().bind(controls.disabledProperty());
            button.managedProperty().bind(button.visibleProperty());
        }
        var bar = new HBox(4, connection, controls, divider, pin, shot, rotate, paste, more);
        bar.setAlignment(Pos.CENTER_LEFT);
        bar.getStyleClass().add("mirror-topbar");
        bar.setMaxSize(Region.USE_PREF_SIZE, Region.USE_PREF_SIZE);
        strip.getStyleClass().addAll("mirror", "toolbar-strip");
        strip.getStylesheets().add(STYLE);
        strip.getChildren().add(bar);
        strip.setPrefHeight(STRIP_HEIGHT);
        strip.setMinHeight(STRIP_HEIGHT);
        strip.setMaxHeight(STRIP_HEIGHT);
        toolbar.setAutoFix(false);
        toolbar.setHideOnEscape(false);
        dismiss.setOnFinished(e -> hideToolbar());
        javafx.event.EventHandler<MouseEvent> trackEdge = e -> {
            double y = display.sceneToLocal(e.getSceneX(), e.getSceneY()).getY();
            atTop = y >= 0 && y <= HOT_EDGE + (image.getImage() == null ? 0 : image.getBoundsInParent().getMinY());
            if (atTop && drag == null) showToolbar();
            else scheduleDismiss();
        };
        display.addEventHandler(MouseEvent.MOUSE_MOVED, trackEdge);
        display.addEventHandler(MouseEvent.MOUSE_ENTERED, trackEdge);
        display.setOnMouseExited(e -> {
            atTop = false;
            scheduleDismiss();
        });
        strip.setOnMouseEntered(e -> {
            overStrip = true;
            dismiss.stop();
        });
        strip.setOnMouseExited(e -> {
            overStrip = false;
            scheduleDismiss();
        });
        menu.setOnShowing(e -> dismiss.stop());
        menu.setOnHidden(e -> scheduleDismiss());
        placeholder.setPadding(new javafx.geometry.Insets(0, 8, 0, 8));
        mark.visibleProperty().bind(display.heightProperty().greaterThan(280));
        mark.managedProperty().bind(mark.visibleProperty());
        hint.setWrapText(true);
        hint.setTextAlignment(javafx.scene.text.TextAlignment.CENTER);
        getChildren().add(display);
        menu.getStyleClass().add("mirror-menu");
        menu.getScene().getStylesheets().add(STYLE);
        statistics.getStyleClass().add("readout");
        setDark(dark);
        waiting("mirror.connecting");
    }

    private record Drag(boolean resize, double x, double y, double left, double top, double w, double h, double maxHeight) {}
    private Drag drag;

    private boolean resizeCorner(MouseEvent e) {
        return e.getSceneX() >= getWidth() - 16 && e.getSceneY() >= getHeight() - 16;
    }

    Scene floatingScene(Stage stage, int width, int height) {
        stage.initStyle(StageStyle.TRANSPARENT);
        var scene = new Scene(this, width, height, Color.TRANSPARENT);
        scene.getAccelerators().put(new KeyCodeCombination(KeyCode.W, KeyCombination.SHORTCUT_DOWN), actions.onClose());
        scene.getAccelerators().put(new KeyCodeCombination(KeyCode.M, KeyCombination.SHORTCUT_DOWN),
                () -> stage.setIconified(true));
        // Claim the whole gesture before the phone receives a touch-down.
        display.addEventFilter(MouseEvent.MOUSE_MOVED, e -> display.setCursor(e.isAltDown()
                ? Cursor.OPEN_HAND : resizeCorner(e) ? Cursor.SE_RESIZE : Cursor.DEFAULT));
        display.addEventFilter(MouseEvent.MOUSE_PRESSED, e -> {
            if (e.getButton() != MouseButton.PRIMARY || !(e.isAltDown() || resizeCorner(e))) return;
            hideToolbar();
            var screens = Screen.getScreensForRectangle(e.getScreenX(), e.getScreenY(), 1, 1);
            var bounds = (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
            double maxHeight = Math.min(bounds.getMaxY() - stage.getY(),
                    (bounds.getMaxX() - stage.getX()) * stage.getHeight() / stage.getWidth());
            drag = new Drag(!e.isAltDown(), e.getScreenX(), e.getScreenY(), stage.getX(), stage.getY(),
                    stage.getWidth(), stage.getHeight(), maxHeight);
            display.setCursor(drag.resize ? Cursor.SE_RESIZE : Cursor.CLOSED_HAND);
            e.consume();
        });
        display.addEventFilter(MouseEvent.MOUSE_DRAGGED, e -> {
            if (drag == null) return;
            double dx = e.getScreenX() - drag.x, dy = e.getScreenY() - drag.y;
            if (drag.resize) {
                double ratio = drag.w / drag.h;
                double delta = (dx * ratio + dy) / (ratio * ratio + 1);
                double h = Math.max(Math.min(drag.h + delta, drag.maxHeight),
                        Math.max(stage.getMinHeight(), stage.getMinWidth() / ratio));
                stage.setWidth(Math.round(h * ratio));
                stage.setHeight(Math.round(h));
            } else {
                stage.setX(drag.left + dx);
                stage.setY(drag.top + dy);
            }
            e.consume();
        });
        display.addEventFilter(MouseEvent.MOUSE_RELEASED, e -> {
            if (drag == null || e.getButton() != MouseButton.PRIMARY) return;
            drag = null;
            display.setCursor(Cursor.DEFAULT);
            MirrorWindow.clampIntoVisualBounds(stage);
            e.consume();
        });
        return scene;
    }

    private void showToolbar() {
        dismiss.stop();
        if (owner != null) return;
        var top = display.localToScreen(display.getWidth() / 2, 0);
        if (top == null) return;
        // Leave room for the capsule shadow. Hidden actions remain in More.
        double available = display.getWidth();
        rotate.setVisible(available >= 304);
        paste.setVisible(available >= 340);
        strip.setPrefWidth(296 + (rotate.isVisible() ? 36 : 0) + (paste.isVisible() ? 36 : 0));
        refreshPin();
        owner = getScene().getWindow();
        var screens = Screen.getScreensForRectangle(top.getX(), top.getY(), 1, 1);
        var bounds = (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
        double y = owner.getY() - STRIP_HEIGHT;
        if (y >= bounds.getMinY()) {
            // Keep the entire popup (including its shadow) above the phone.
            double width = strip.getPrefWidth();
            double x = Math.clamp(top.getX() - width / 2, bounds.getMinX(), bounds.getMaxX() - width);
            toolbar.getContent().add(strip);
            toolbar.show(owner, x, y);
        } else {
            // At the desktop edge there is no room for a popup. Reserve a separate
            // row only while visible so the image and its touch coordinates stay paired.
            getChildren().addFirst(strip);
        }
        owner.xProperty().addListener(moved);
        owner.yProperty().addListener(moved);
        owner.widthProperty().addListener(moved);
        owner.heightProperty().addListener(moved);
        owner.focusedProperty().addListener(moved);
    }

    private void scheduleDismiss() {
        // Allow crossing the gap to the toolbar without resetting the timer on every move.
        if (owner != null && !overStrip && !atTop && !menu.isShowing()
                && dismiss.getStatus() != javafx.animation.Animation.Status.RUNNING) {
            dismiss.playFromStart();
        }
    }

    private void hideToolbar() {
        if (owner == null) return;
        owner.xProperty().removeListener(moved);
        owner.yProperty().removeListener(moved);
        owner.widthProperty().removeListener(moved);
        owner.heightProperty().removeListener(moved);
        owner.focusedProperty().removeListener(moved);
        owner = null;
        dismiss.stop();
        menu.hide();
        toolbar.hide();
        toolbar.getContent().clear();
        getChildren().remove(strip);
        overStrip = atTop = false;
    }

    void setDark(boolean dark) {
        strip.pseudoClassStateChanged(DARK, dark);
        pseudoClassStateChanged(DARK, dark);
        menu.getStyleClass().remove("night");
        if (dark) menu.getStyleClass().add("night");
        var asset = getClass().getResource(dark ? "/brand/dark.png" : "/brand/light.png");
        if (asset != null) mark.setImage(new Image(asset.toExternalForm()));
    }

    private Button tool(String key, String path, Runnable action) {
        var glyph = new SVGPath();
        glyph.setContent(path);
        glyph.getStyleClass().add("glyph");
        var button = new Button("", glyph);
        button.getStyleClass().add("mirror-tool");
        button.setFocusTraversable(false);
        String shortcut = entries.stream().filter(e -> e.action() == action && e.shortcutText() != null)
                .map(e -> "   " + e.shortcutText()).findFirst().orElse("");
        var tip = new Tooltip();
        button.setTooltip(tip);
        Runnable refresh = () -> {
            String label = t(key.equals("mirror.pin") && actions.topState().getAsBoolean() ? "mirror.unpin" : key);
            button.setAccessibleText(label);
            tip.setText(label + shortcut);
        };
        refresh.run();
        toolLabels.add(refresh);
        button.setOnAction(e -> action.run());
        return button;
    }

    void refreshPin() {
        pin.pseudoClassStateChanged(PseudoClass.getPseudoClass("pinned"), actions.topState().getAsBoolean());
        toolLabels.forEach(Runnable::run);
    }

    private void toggleMenu() {
        if (menu.isShowing()) { menu.hide(); return; }
        menu.getItems().clear();
        item(actions.onToggleTop(), actions.topState().getAsBoolean() ? t("mirror.unpin") : t("mirror.pin"));
        item(actions.onScreenshot(), t("st.shot"));
        item(actions.onRotate(), t("st.rotate"));
        item(actions.onPaste(), t("mirror.paste"));
        item(actions.onTextInput(), t("mirror.type"));
        menu.getItems().add(new SeparatorMenuItem());
        item(actions.onVolumeUp(), t("mirror.volumeUp"));
        item(actions.onVolumeDown(), t("mirror.volumeDown"));
        item(actions.onPower(), t("mirror.power"));
        menu.getItems().add(new SeparatorMenuItem());
        item(actions.onAbout(), t("mirror.about"));
        item(actions.onClose(), t("mirror.stop"));
        var footer = new CustomMenuItem(statistics, false);
        footer.setDisable(true);
        menu.getItems().addAll(new SeparatorMenuItem(), footer);
        menu.show(more, Side.BOTTOM, 0, 4);
    }

    private void item(Runnable action, String label) {
        var item = new MenuItem(label);
        if (action != actions.onAbout() && action != actions.onClose() && action != actions.onToggleTop())
            item.setDisable(controls.isDisabled());
        item.setOnAction(e -> action.run());
        entries.stream().filter(e -> e.action() == action && e.shortcut() != null).findFirst()
                .ifPresent(e -> item.setAccelerator(e.shortcut()));
        menu.getItems().add(item);
    }

    private void state(String text) {
        // The overlay uses the dot as its visual state; the full label remains
        // available to VoiceOver and the tooltip without widening the capsule.
        connection.setText("");
        connection.setAccessibleText(text);
        stateTip.setText(text);
    }

    private String waitingKey;
    private String latestStats;

    void refreshLanguage() {
        menu.hide();
        toolLabels.forEach(Runnable::run);
        if (placeholder.isVisible()) waiting(waitingKey);
        else {
            state(t("mirror.live"));
            statistics.setText(latestStats == null ? t("mirror.measuring") : formatStats(latestStats));
        }
    }

    private static String formatStats(String text) {
        return text.replace(" | ", "   ·   ").replace("解码", t("mirror.decoded")).replace("丢帧", t("mirror.dropped"));
    }

    private void waiting(String key) {
        waitingKey = key;
        latestStats = null;
        String heading = t(key + ".title");
        String explanation = t(key + ".hint");
        state(t(key));
        controls.setDisable(true);
        title.setText(heading);
        hint.setText(explanation);
        placeholder.setVisible(true);
        connection.pseudoClassStateChanged(PseudoClass.getPseudoClass("live"), false);
        statistics.setText(heading);
    }

    void videoReady() {
        state(t("mirror.live"));
        if (placeholder.isVisible()) statistics.setText(t("mirror.measuring"));
        controls.setDisable(false);
        placeholder.setVisible(false);
        connection.pseudoClassStateChanged(PseudoClass.getPseudoClass("live"), true);
    }

    void sessionMessage(String text) {
        if (text.startsWith("FPS ")) {
            if (!placeholder.isVisible()) {
                latestStats = text;
                statistics.setText(formatStats(text));
            }
        } else if (text.startsWith("连接中断")) {
            waiting("mirror.retry");
        } else if (text.contains("设备侧无画面输出")) {
            waiting("mirror.pending");
        } else if (text.startsWith("连接失败") || text.equals("已断开")) {
            waiting("mirror.failed");
        }
    }

    void feedback(String key, String message) {
        switch (key) {
            case "mw.init" -> { }
            case "mw.startFail" -> waiting("mirror.start");
            default -> {
                toast.setText(message);
                toast.setVisible(true);
                timeout.playFromStart();
            }
        }
    }

    void about() { feedback("about", t("mirror.credit")); }

    // The transient toolbar never contributes to the long edge across rotations.
    static double[] videoSize(double ratio, double longEdge, double maxWidth, double maxHeight) {
        double h = Math.min(Math.min(maxWidth / ratio, maxHeight), longEdge / Math.max(1, ratio));
        return new double[]{Math.round(h * ratio), Math.round(h)};
    }

    void fit(Stage window, double ratio) {
        if (window.isMaximized() || window.isFullScreen()) return;
        var screens = Screen.getScreensForRectangle(window.getX(), window.getY(), window.getWidth(), window.getHeight());
        var bounds = (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
        double border = window.getWidth() - getScene().getWidth();
        double header = window.getHeight() - getScene().getHeight();
        double edge = Math.max(getScene().getWidth(), getScene().getHeight());
        double[] size = videoSize(ratio, Math.max(edge, 280), bounds.getWidth() - 24 - border,
                bounds.getHeight() - 24 - header);
        window.setWidth(Math.max(window.getMinWidth(), size[0] + border));
        window.setHeight(Math.max(window.getMinHeight(), size[1] + header));
        MirrorWindow.clampIntoVisualBounds(window);
    }

    void dispose() {
        timeout.stop();
        hideToolbar();
    }
}
