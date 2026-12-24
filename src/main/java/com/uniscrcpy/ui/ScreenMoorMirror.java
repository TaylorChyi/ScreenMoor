package com.uniscrcpy.ui;

import javafx.animation.PauseTransition;
import javafx.css.PseudoClass;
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
    /** Apple-style mirroring keeps the phone canvas intact; controls float over its top edge. */
    static final int BAR_HEIGHT = 0;
    private static final PseudoClass DARK = PseudoClass.getPseudoClass("dark");
    static final String STYLE = ScreenMoorMirror.class.getResource("/css/screenmoor-mirror.css").toExternalForm();
    private static final String BACK = "M13 3 L6 10 L13 17";
    private static final String HOME = "M2 9 L10 2 L18 9 V16 Q18 18 16 18 H12 V12 H8 V18 H4 Q2 18 2 16 Z";
    private static final String RECENT = "M3 12 V4 Q3 2 5 2 H14 M8 6 H17 Q19 6 19 8 V16 Q19 18 17 18 H8 Q6 18 6 16 V8 Q6 6 8 6Z";
    private static final String CAMERA = "M4 6 H6 L8 3 H12 L14 6 H16 Q19 6 19 9 V15 Q19 17 16 17 H4 Q1 17 1 15 V9 Q1 6 4 6Z M13.5 11 A3.5 3.5 0 1 1 6.5 11 A3.5 3.5 0 1 1 13.5 11Z";
    private static final String ROTATE = "M3 8 A7.5 7.5 0 1 1 5 16 M3 2 V8 H9";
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
        var camera = tool("st.shot", CAMERA, actions.onScreenshot());
        var rotate = tool("st.rotate", ROTATE, actions.onRotate());
        camera.disableProperty().bind(controls.disableProperty());
        rotate.disableProperty().bind(controls.disableProperty());
        // Keep the top layer to navigation + More, matching iPhone Mirroring's
        // small two-button chrome. Screenshot/rotation remain in More and shortcuts.
        var bar = new HBox(4, connection, controls, more);
        bar.setAlignment(Pos.CENTER_LEFT);
        bar.getStyleClass().add("mirror-topbar");
        bar.setMaxSize(Region.USE_PREF_SIZE, Region.USE_PREF_SIZE);
        StackPane.setAlignment(bar, Pos.TOP_CENTER);
        StackPane.setMargin(bar, new javafx.geometry.Insets(36, 0, 0, 0));
        placeholder.setPadding(new javafx.geometry.Insets(84, 8, 0, 8));
        mark.visibleProperty().bind(display.heightProperty().greaterThan(280));
        mark.managedProperty().bind(mark.visibleProperty());
        hint.setWrapText(true);
        hint.setTextAlignment(javafx.scene.text.TextAlignment.CENTER);
        display.getChildren().add(bar);
        getChildren().add(display);
        menu.getStyleClass().add("mirror-menu");
        menu.getScene().getStylesheets().add(STYLE);
        statistics.getStyleClass().add("readout");
        setDark(dark);
        waiting("mirror.connecting");
    }

    void setDark(boolean dark) {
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
            button.setAccessibleText(t(key));
            tip.setText(t(key) + shortcut);
        };
        refresh.run();
        toolLabels.add(refresh);
        button.setOnAction(e -> action.run());
        return button;
    }

    private void toggleMenu() {
        if (menu.isShowing()) { menu.hide(); return; }
        menu.getItems().clear();
        item(actions.onToggleTop(), actions.topState().getAsBoolean() ? t("mirror.unpin") : t("mirror.pin"));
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
        menu.show(more, Side.TOP, 0, -4);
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

    // Conserve the video long edge across rotations. Window decoration and footer are never swapped.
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
        double edge = Math.max(getScene().getWidth(), getScene().getHeight() - BAR_HEIGHT);
        double[] size = videoSize(ratio, Math.max(edge, 280), bounds.getWidth() - 24 - border,
                bounds.getHeight() - 24 - header - BAR_HEIGHT);
        window.setWidth(Math.max(window.getMinWidth(), size[0] + border));
        window.setHeight(Math.max(window.getMinHeight(), size[1] + header + BAR_HEIGHT));
        MirrorWindow.clampIntoVisualBounds(window);
    }

    void dispose() {
        timeout.stop();
        menu.hide();
    }
}
