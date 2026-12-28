package com.uniscrcpy.ui;

import javafx.animation.PauseTransition;
import javafx.animation.FadeTransition;
import javafx.animation.ScaleTransition;
import javafx.beans.InvalidationListener;
import javafx.css.PseudoClass;
import javafx.scene.Cursor;
import javafx.scene.Scene;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyCodeCombination;
import javafx.scene.input.KeyCombination;
import javafx.scene.input.MouseButton;
import javafx.scene.input.MouseEvent;
import javafx.stage.StageStyle;
import javafx.stage.Popup;
import javafx.stage.Window;
import javafx.geometry.Pos;
import javafx.geometry.Rectangle2D;
import javafx.scene.Node;
import javafx.geometry.Side;
import javafx.scene.control.*;
import javafx.scene.Group;
import javafx.animation.Transition;
import javafx.scene.image.ImageView;
import javafx.scene.layout.*;
import javafx.scene.shape.Circle;
import javafx.scene.shape.SVGPath;
import javafx.stage.Screen;
import javafx.stage.Stage;
import javafx.util.Duration;

import java.util.List;
import java.util.function.Consumer;
import java.util.function.Supplier;
import javafx.geometry.Point2D;

import static com.uniscrcpy.util.I18n.t;

/** ScreenMoor's USB viewer. All pointer coordinates stay local to the unpadded image. */
final class ScreenMoorMirror extends VBox {
    private static final int HOT_EDGE = 18;
    private static final int TOP_ZONE = 48;
    private static final int MARGIN = 10;
    private Consumer<Boolean> titleBar = visible -> {};
    private Supplier<Point2D> pointer;
    private static final int THICKNESS = 64;
    private static final int END_INSET = 16; // transparent shadow margin beyond the track
    private final StackPane strip = new StackPane();
    private final Popup toolbar = new Popup();
    private final FadeTransition toolbarFade = new FadeTransition(Duration.millis(85), strip);
    private final PauseTransition shotReset = new PauseTransition(Duration.millis(750));
    private ScaleTransition pinPress;
    private ScaleTransition shutter;
    private ScaleTransition dockPulse;
    private final PauseTransition dismiss = new PauseTransition(Duration.millis(500));
    private final InvalidationListener moved = ignored -> followWindow();
    private final javafx.beans.value.ChangeListener<Boolean> focusChanged = (o, old, focused) -> {
        if (!focused) hideToolbar();
    };
    private Window owner;
    private boolean overStrip;
    private boolean atEdge;
    private boolean fadingOut;
    private final GridPane bar = new GridPane(4, 4);
    private final Region divider = new Region();
    private Side dock = Side.TOP;
    private Side rail = Side.TOP;
    private double position = 0.5;
    private Runnable miniAction;
    private boolean miniMode;

    void setMiniAction(Runnable action) { miniAction = action; }

    void setMiniMode(boolean value) {
        miniMode = value;
        if (value) {
            menu.hide();
            closeToolbar();
        }
    }
    record ToolbarPlacement(Side side, double position) { }

    ToolbarPlacement toolbarPlacement() { return new ToolbarPlacement(dock, position); }

    void setToolbarPlacement(Side side, double fraction) {
        dock = side == null ? Side.TOP : side;
        rail = dock;
        position = Double.isFinite(fraction) ? Math.clamp(fraction, 0, 1) : 0.5;
        if (owner != null) placeToolbar();
    }
    private record Grab(double x, double y, double fraction) {}
    private Grab grab;
    private boolean sliding;
    private static final PseudoClass DARK = PseudoClass.getPseudoClass("dark");
    static final String STYLE = ScreenMoorMirror.class.getResource("/css/screenmoor-mirror.css").toExternalForm();
    private static final String BACK = "M13 3 L6 10 L13 17";
    private static final String HOME = "M2 9 L10 2 L18 9 V16 Q18 18 16 18 H12 V12 H8 V18 H4 Q2 18 2 16 Z";
    private static final String RECENT = "M3 12 V4 Q3 2 5 2 H14 M8 6 H17 Q19 6 19 8 V16 Q19 18 17 18 H8 Q6 18 6 16 V8 Q6 6 8 6Z";
    private static final String PIN = "M5 2 H15 L13 4 V9 L16 12 V13 H4 V12 L7 9 V4 Z M10 13 V18";
    private static final String CAMERA = "M3 6 H6 L8 3 H12 L14 6 H17 Q19 6 19 8 V15 Q19 17 17 17 H3 Q1 17 1 15 V8 Q1 6 3 6 Z M13.5 11 A3.5 3.5 0 1 1 6.5 11 A3.5 3.5 0 1 1 13.5 11 Z";
    private static final String CHECK = "M3 10 L8 15 L17 5";
    private static final String ROTATE = "M3 8 A7.5 7.5 0 1 1 4 15 M3 3 V8 H8";
    private static final String PASTE = "M7 4 H5 Q3 4 3 6 V16 Q3 18 5 18 H15 Q17 18 17 16 V6 Q17 4 15 4 H13 M7 2 H13 V6 H7 Z M7 10 H13 M7 14 H11";
    private static final String MORE = "M3 10 h0.1 M10 10 h0.1 M17 10 h0.1";

    final StackPane display = new StackPane();
    private final Label connection = new Label();
    private final Label title = new Label();
    private final Label hint = new Label();
    final WaitingSketch sketch = new WaitingSketch();
    private final VBox placeholder = new VBox(8, sketch.art, title, hint);
    private final FadeTransition coverFade = new FadeTransition(Duration.millis(180), placeholder);
    private final Pane lockArt = new Pane();
    private final SVGPath shackle = WaitingSketch.path("M6 20V11C6 2 22 2 22 11V20", "transparent");
    private final javafx.animation.TranslateTransition lockClose =
            new javafx.animation.TranslateTransition(Duration.millis(180), shackle);

    // Match WorkspaceView.Sketch in a fixed coordinate space so the text never moves.
    static final class WaitingSketch extends Transition {
        final Pane art = new Pane();
        private final SVGPath pointer = path("M37 23V40L42 36 46 43 50 41 46 34H53Z", "-ink");
        private final SVGPath click = path("M30 24L26 23M33 19L31 15M43 19L46 16", "transparent");
        private final Group phone = new Group(
                path("M68 58L75 16 79 14 104 17 106 20 99 62 96 65 71 62Z", "-ink"),
                path("M71 58L78 18 80 16 103 19 104 21 97 61 95 63 73 60Z", "-video"),
                path("M88 20L94 21M81 57.5L88 58.5M75 37L100 40M85 31L91 25M90 32L94 28", "transparent"));
        private final SVGPath reply = path("M96 7V1M103 10L108 4M109 16L115 14", "transparent");
        private final SVGPath echo = path("M6 31L1 29M5 24L2 19", "transparent");

        WaitingSketch() {
            art.setPrefSize(118, 68);
            art.setMaxSize(118, 68);
            art.setMouseTransparent(true);
            art.getChildren().addAll(
                    path("M11 50L13 12 16 10 74 6 76 9 74 48 16 53Z", "-ink"),
                    path("M14 49L16 14 18 13 73 9 72 46Z M13 50L72 47 84 54 81 57 31 62 4 57 4 55Z", "-video"),
                    path("M4 56L30 59 83 54M24 53L68 50M34 55L56 53.5", "transparent"),
                    pointer, click, phone, reply, echo);
            setCycleDuration(Duration.seconds(2.4));
            setCycleCount(INDEFINITE);
            setInterpolator(javafx.animation.Interpolator.LINEAR);
        }

        private static SVGPath path(String data, String fill) {
            var path = new SVGPath();
            path.setContent(data);
            path.setStyle("-fx-stroke: -ink; -fx-stroke-width: 1.8; -fx-stroke-line-cap: round; "
                    + "-fx-stroke-line-join: round; -fx-fill: " + fill + ";");
            return path;
        }

        private static double pulse(double time, double centre, double radius) {
            return (1 + Math.cos(Math.PI * Math.min(1, Math.abs(time - centre) / radius))) / 2;
        }

        @Override protected void interpolate(double fraction) {
            double time = fraction * 2.4;
            double tap = pulse(time, 0.45, 0.42);
            pointer.setTranslateX(-4 * tap);
            pointer.setTranslateY(-3 * tap);
            click.setTranslateX(pointer.getTranslateX());
            click.setTranslateY(pointer.getTranslateY());
            phone.setTranslateY(-4 * pulse(time, 1.08, 0.38));
            click.setOpacity(0.14 + 0.86 * pulse(time, 0.52, 0.30));
            reply.setOpacity(0.14 + 0.86 * pulse(time, 1.18, 0.44));
            echo.setOpacity(0.14 + 0.86 * pulse(time, 1.78, 0.36));
        }

        void setWaiting(boolean active) {
            if (active && !Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"))) {
                play();
            } else {
                stop();
                interpolate(0);
                click.setOpacity(1);
                reply.setOpacity(1);
                echo.setOpacity(1);
            }
        }
    }

    private static final class ActivityDots extends Transition {
        private final HBox dots = new HBox(3);
        private final Label label;

        ActivityDots(Label label) {
            this.label = label;
            for (int i = 0; i < 3; i++) {
                var dot = new Circle(2);
                dot.fillProperty().bind(label.textFillProperty());
                dots.getChildren().add(dot);
            }
            setCycleDuration(Duration.seconds(1.2));
            setCycleCount(INDEFINITE);
            setInterpolator(javafx.animation.Interpolator.LINEAR);
        }

        @Override protected void interpolate(double fraction) {
            for (int i = 0; i < 3; i++) {
                var dot = dots.getChildren().get(i);
                double lift = Math.max(0, Math.sin(2 * Math.PI * (fraction - i / 6.0)));
                dot.setTranslateY(-3 * lift);
                dot.setOpacity(0.35 + 0.65 * lift);
            }
        }

        void active(boolean busy) {
            label.setGraphic(busy ? dots : null);
            if (busy && !Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"))) play();
            else stop();
        }
    }

    private final Label toast = new Label();
    private final ActivityDots noticeDots = new ActivityDots(toast);
    private final PauseTransition timeout = new PauseTransition(Duration.seconds(3));
    private final ContextMenu menu = new ContextMenu();
    private final Label statistics = new Label(t("mirror.waiting"));
    private final ActivityDots statsDots = new ActivityDots(statistics);
    private final Tooltip stateTip = new Tooltip();
    private final List<Button> controls;
    private final Button more;
    private final Button pin;
    final Button shot;
    private final Node cameraGlyph;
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
        image.imageProperty().addListener((o, old, frame) -> {
            if (frame != null && !awaitClearFrame) videoReady();
        });
        VBox.setMargin(sketch.art, new javafx.geometry.Insets(0, 0, 10, 0));
        placeholder.setAlignment(Pos.CENTER);
        placeholder.getStyleClass().add("waiting");
        lockArt.setPrefSize(30, 34);
        lockArt.setMaxSize(30, 34);
        var lockBody = WaitingSketch.path("M3 17H25V32H3Z", "-ink");
        lockArt.getChildren().addAll(shackle, lockBody);
        lockArt.setVisible(false);
        lockArt.managedProperty().bind(lockArt.visibleProperty());
        placeholder.getChildren().add(1, lockArt);
        title.getStyleClass().add("heading");
        hint.getStyleClass().add("hint");
        toast.getStyleClass().add("notice");
        toast.setVisible(false);
        toast.setMouseTransparent(true);
        toast.maxWidthProperty().bind(display.widthProperty().subtract(24));
        toast.setWrapText(true);
        StackPane.setAlignment(toast, Pos.BOTTOM_CENTER);
        StackPane.setMargin(toast, new javafx.geometry.Insets(0, 0, 14, 0));
        timeout.setOnFinished(e -> clearNotice());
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
        divider.getStyleClass().add("tool-divider");
        pin = tool("mirror.pin", PIN, actions.onToggleTop());
        pin.setId("pin");
        pin.setOnAction(e -> {
            pressPin();
            actions.onToggleTop().run();
        });
        shot = tool("st.shot", CAMERA, actions.onScreenshot());
        shot.setId("shot");
        cameraGlyph = shot.getGraphic();
        shotReset.setOnFinished(e -> shot.setGraphic(cameraGlyph));
        rotate = tool("st.rotate", ROTATE, actions.onRotate());
        paste = tool("mirror.paste", PASTE, actions.onPaste());
        controls = List.of(tool("st.back", BACK, actions.onBack()), tool("st.home", HOME, actions.onHome()),
                tool("st.recent", RECENT, actions.onRecent()), shot, rotate, paste);
        bar.getChildren().add(connection);
        bar.getChildren().addAll(controls.subList(0, 3));
        bar.getChildren().addAll(divider, pin, shot, rotate, paste, more);
        bar.setAlignment(Pos.CENTER);
        bar.getStyleClass().add("mirror-topbar");
        bar.setMaxSize(Region.USE_PREF_SIZE, Region.USE_PREF_SIZE);
        strip.getStyleClass().addAll("mirror", "toolbar-strip");
        strip.getStylesheets().add(STYLE);
        strip.getChildren().add(bar);
        strip.setMinSize(USE_PREF_SIZE, USE_PREF_SIZE);
        strip.setMaxSize(USE_PREF_SIZE, USE_PREF_SIZE);
        strip.setCursor(Cursor.OPEN_HAND);
        strip.addEventFilter(MouseEvent.MOUSE_PRESSED, this::grabToolbar);
        strip.addEventFilter(MouseEvent.MOUSE_DRAGGED, this::slideToolbar);
        strip.addEventFilter(MouseEvent.MOUSE_RELEASED, this::releaseToolbar);
        toolbar.setAutoFix(false);
        toolbar.setHideOnEscape(false);
        dismiss.setOnFinished(e -> checkDismiss());
        javafx.event.EventHandler<MouseEvent> trackEdge = e -> {
            if (miniMode) return;
            if (drag != null || e.isPrimaryButtonDown()) return;
            double x = e.getSceneX(), y = e.getSceneY();
            boolean top = y >= 0 && y <= TOP_ZONE;
            atEdge = top || switch (rail) {
                case LEFT -> x <= HOT_EDGE;
                case RIGHT -> x >= display.getWidth() - HOT_EDGE;
                case BOTTOM -> y >= display.getHeight() - HOT_EDGE;
                case TOP -> false;
            };
            overStrip = false;
            if (atEdge) showToolbar();
            else scheduleDismiss();
        };
        display.addEventHandler(MouseEvent.MOUSE_MOVED, trackEdge);
        display.addEventHandler(MouseEvent.MOUSE_ENTERED, trackEdge);
        display.setOnMouseExited(e -> {
            atEdge = false;
            scheduleDismiss();
        });
        strip.setOnMouseEntered(e -> {
            atEdge = false;
            overStrip = true;
            dismiss.stop();
            if (fadingOut) revealToolbar();
        });
        strip.setOnMouseExited(e -> {
            overStrip = false;
            scheduleDismiss();
        });
        menu.setOnShowing(e -> {
            dismiss.stop();
            if (fadingOut) revealToolbar();
            statsDots.active(!placeholder.isVisible() && latestStats == null);
        });
        menu.setOnHidden(e -> {
            statsDots.active(false);
            scheduleDismiss();
        });
        placeholder.setPadding(new javafx.geometry.Insets(0, 8, 0, 8));
        hint.setWrapText(true);
        hint.setTextAlignment(javafx.scene.text.TextAlignment.CENTER);
        getChildren().add(display);
        menu.getStyleClass().add("mirror-menu");
        menu.getScene().getStylesheets().add(STYLE);
        statistics.getStyleClass().add("readout");
        setDark(dark);
        waiting("mirror.connecting");
    }

    private record Drag(double offsetX, double offsetY) {}
    private Drag drag;

    Scene floatingScene(Stage stage, int width, int height) {
        // Keep native window controls. The packaged Mac helper overlays them on the viewport.
        stage.initStyle(StageStyle.DECORATED);
        var scene = new Scene(this, width, height);
        scene.getAccelerators().put(new KeyCodeCombination(KeyCode.W, KeyCombination.SHORTCUT_DOWN), actions.onClose());
        scene.getAccelerators().put(new KeyCodeCombination(KeyCode.M, KeyCombination.SHORTCUT_DOWN),
                () -> stage.setIconified(true));
        // Claim the whole gesture before the phone receives a touch-down.
        display.addEventFilter(MouseEvent.MOUSE_MOVED, e ->
                display.setCursor(e.isAltDown() ? Cursor.OPEN_HAND : Cursor.DEFAULT));
        display.addEventFilter(MouseEvent.MOUSE_PRESSED, e -> {
            if (MirrorShotPreview.contains(e.getTarget())) return;
            if (!e.isAltDown() || e.getButton() != MouseButton.PRIMARY || stage.isFullScreen()) return;
            hideToolbar();
            drag = new Drag(e.getScreenX() - stage.getX(), e.getScreenY() - stage.getY());
            display.setCursor(Cursor.CLOSED_HAND);
            e.consume();
        });
        display.addEventFilter(MouseEvent.MOUSE_DRAGGED, e -> {
            if (drag == null) return;
            stage.setX(e.getScreenX() - drag.offsetX);
            stage.setY(e.getScreenY() - drag.offsetY);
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

    void bindTitleBar(Consumer<Boolean> visibility, Supplier<Point2D> mousePosition) {
        titleBar = visibility;
        pointer = mousePosition;
        titleBar.accept(owner != null);
    }

    private void followWindow() {
        if (owner == null || grab != null) return;
        placeToolbar();
        atEdge = overStrip = false;
        scheduleDismiss();
    }

    private void showToolbar() {
        if (miniMode) return;
        dismiss.stop();
        if (owner != null) {
            if (fadingOut) revealToolbar();
            return;
        }
        owner = getScene().getWindow();
        refreshPin();
        toolbar.getContent().add(strip);
        placeToolbar();
        titleBar.accept(true);
        owner.xProperty().addListener(moved);
        owner.yProperty().addListener(moved);
        owner.widthProperty().addListener(moved);
        owner.heightProperty().addListener(moved);
        owner.focusedProperty().addListener(focusChanged);
        if (motionAllowed()) {
            strip.setOpacity(0);
            revealToolbar();
        } else strip.setOpacity(1);
    }

    private static boolean reducedMotion() {
        return Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"));
    }

    private boolean motionAllowed() {
        return !reducedMotion() && owner != null && owner.isFocused();
    }

    private void revealToolbar() {
        toolbarFade.stop();
        toolbarFade.setOnFinished(null);
        fadingOut = false;
        if (!motionAllowed()) {
            strip.setOpacity(1);
            return;
        }
        toolbarFade.setFromValue(strip.getOpacity());
        toolbarFade.setToValue(1);
        toolbarFade.playFromStart();
    }

    private static Rectangle2D desktop(Window owner) {
        var screens = Screen.getScreensForRectangle(owner.getX() + owner.getWidth() / 2,
                owner.getY() + owner.getHeight() / 2, 1, 1);
        return (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
    }

    private double space(Side side, Rectangle2D bounds) {
        return switch (side) {
            case TOP -> owner.getY() - bounds.getMinY();
            case LEFT -> owner.getX() - bounds.getMinX();
            case RIGHT -> bounds.getMaxX() - owner.getX() - owner.getWidth();
            case BOTTOM -> bounds.getMaxY() - owner.getY() - owner.getHeight();
        };
    }

    private static double stripLength(double span) {
        return span >= 340 ? 368 : span >= 304 ? 332 : 296;
    }

    // Keep a single popup alive through turns so the original press retains mouse capture.
    private void placeToolbar() {
        var bounds = desktop(owner);
        rail = dock;
        if (!sliding && space(dock, bounds) < THICKNESS) {
            for (Side side : Side.values()) {
                if (space(side, bounds) >= THICKNESS) {
                    rail = side;
                    break;
                }
            }
        }
        boolean vertical = rail.isVertical();
        double span = vertical ? owner.getHeight() : owner.getWidth();
        double length = stripLength(span);
        double w = vertical ? THICKNESS : length, h = vertical ? length : THICKNESS;
        boolean resized = strip.getPrefWidth() != w || strip.getPrefHeight() != h;
        if (resized) {
            layoutToolbar(vertical, span);
            strip.setPrefSize(w, h);
        }
        double along = (span - length) / 2 + (position - 0.5) * Math.max(0, span - length + 2 * END_INSET);
        double x = owner.getX() + (vertical ? rail == Side.LEFT ? -w : owner.getWidth() : along);
        double y = owner.getY() + (vertical ? along : rail == Side.TOP ? -h : owner.getHeight());
        // If the outer rail is offscreen, slide it inside without resizing the phone.
        x = Math.clamp(x, bounds.getMinX(), bounds.getMaxX() - w);
        y = Math.clamp(y, bounds.getMinY(), bounds.getMaxY() - h);
        if (rail == Side.TOP && y + h > owner.getY()) y = owner.getY() + getScene().getY();
        if (!toolbar.isShowing()) toolbar.show(owner, x, y);
        else {
            if (resized) toolbar.sizeToScene();
            toolbar.setAnchorX(x);
            toolbar.setAnchorY(y);
        }
    }

    private void layoutToolbar(boolean vertical, double span) {
        rotate.setVisible(span >= 304);
        paste.setVisible(span >= 340);
        int index = 0;
        for (Node node : bar.getChildren()) {
            node.setManaged(node.isVisible());
            if (!node.isVisible()) continue;
            GridPane.setConstraints(node, vertical ? 0 : index, vertical ? index : 0,
                    1, 1, javafx.geometry.HPos.CENTER, javafx.geometry.VPos.CENTER);
            index++;
        }
        bar.pseudoClassStateChanged(PseudoClass.getPseudoClass("vertical"), vertical);
    }

    private void grabToolbar(MouseEvent e) {
        if (e.getButton() != MouseButton.PRIMARY) return;
        dismiss.stop();
        double fraction = rail.isVertical() ? (e.getScreenY() - toolbar.getY()) / strip.getHeight()
                : (e.getScreenX() - toolbar.getX()) / strip.getWidth();
        grab = new Grab(e.getScreenX(), e.getScreenY(), fraction);
    }

    private void slideToolbar(MouseEvent e) {
        if (grab == null) return;
        if (!sliding && Math.hypot(e.getScreenX() - grab.x, e.getScreenY() - grab.y) < 5) return;
        if (!sliding) dock = rail;
        sliding = true;
        strip.setCursor(Cursor.CLOSED_HAND);
        double x = e.getScreenX() - owner.getX(), y = e.getScreenY() - owner.getY();
        double w = owner.getWidth(), h = owner.getHeight();
        // Signed distances also select the correct side outside the window.
        Side previous = dock;
        double nearest = Double.POSITIVE_INFINITY;
        for (Side side : Side.values()) {
            double distance = switch (side) {
                case TOP -> y;
                case BOTTOM -> h - y;
                case LEFT -> x;
                case RIGHT -> w - x;
            };
            if (side == previous) distance -= 10;
            if (distance < nearest) {
                nearest = distance;
                dock = side;
            }
        }
        double span = dock.isVertical() ? h : w;
        double length = stripLength(span);
        double travel = span - length + 2 * END_INSET;
        double offset = (dock.isVertical() ? y : x) - grab.fraction * length;
        position = travel > 0 ? Math.clamp((offset + END_INSET) / travel, 0, 1) : 0.5;
        placeToolbar();
        if (previous != dock) pulseDock();
        e.consume();
    }

    private void releaseToolbar(MouseEvent e) {
        if (grab == null || e.getButton() != MouseButton.PRIMARY) return;
        grab = null;
        if (sliding) {
            sliding = false;
            placeToolbar();
            strip.setCursor(Cursor.OPEN_HAND);
            if (dockPulse != null) dockPulse.stop();
            strip.setScaleX(1);
            strip.setScaleY(1);
            for (Node node : bar.getChildren()) if (node instanceof Button button) button.disarm();
            e.consume();
        }
        scheduleDismiss();
    }

    // Crossing the native title bar or a transparent popup margin can produce an
    // exit without a corresponding JavaFX enter. Recheck only during that gap.
    private void checkDismiss() {
        if (owner == null || grab != null || menu.isShowing() || overStrip || atEdge) return;
        if (pointer != null) {
            var point = pointer.get();
            double x = point.getX(), y = point.getY();
            if (inside(x, y, owner.getX(), owner.getY(), owner.getWidth(), TOP_ZONE)
                    || inside(x, y, toolbar.getX(), toolbar.getY(), toolbar.getWidth(), toolbar.getHeight())) {
                dismiss.playFromStart();
                return;
            }
        }
        hideToolbar();
    }

    private static boolean inside(double x, double y, double left, double top, double width, double height) {
        return x >= left - MARGIN && x <= left + width + MARGIN
                && y >= top - MARGIN && y <= top + height + MARGIN;
    }

    private void scheduleDismiss() {
        // Allow crossing the gap to the toolbar without resetting the timer on every move.
        if (owner != null && grab == null && !overStrip && !atEdge && !menu.isShowing()
                && dismiss.getStatus() != javafx.animation.Animation.Status.RUNNING) {
            dismiss.playFromStart();
        }
    }

    private void hideToolbar() {
        if (owner == null) return;
        if (motionAllowed() && toolbar.isShowing() && strip.getOpacity() > 0.02) {
            toolbarFade.stop();
            fadingOut = true;
            toolbarFade.setFromValue(strip.getOpacity());
            toolbarFade.setToValue(0);
            toolbarFade.setOnFinished(e -> closeToolbar());
            toolbarFade.playFromStart();
            return;
        }
        closeToolbar();
    }

    private void closeToolbar() {
        if (owner == null) return;
        toolbarFade.stop();
        toolbarFade.setOnFinished(null);
        fadingOut = false;
        if (pinPress != null) pinPress.stop();
        pin.getGraphic().setScaleX(1);
        pin.getGraphic().setScaleY(1);
        resetShot();
        owner.xProperty().removeListener(moved);
        owner.yProperty().removeListener(moved);
        owner.widthProperty().removeListener(moved);
        owner.heightProperty().removeListener(moved);
        owner.focusedProperty().removeListener(focusChanged);
        owner = null;
        dismiss.stop();
        menu.hide();
        toolbar.hide();
        titleBar.accept(false);
        toolbar.getContent().clear();
        strip.setOpacity(1);
        grab = null;
        sliding = false;
        strip.setCursor(Cursor.OPEN_HAND);
        overStrip = atEdge = false;
    }

    void setDark(boolean dark) {
        strip.pseudoClassStateChanged(DARK, dark);
        pseudoClassStateChanged(DARK, dark);
        menu.getStyleClass().remove("night");
        if (dark) menu.getStyleClass().add("night");
    }

    static SVGPath glyph(String path) {
        var glyph = new SVGPath();
        glyph.setContent(path);
        glyph.getStyleClass().add("glyph");
        return glyph;
    }

    private Button tool(String key, String path, Runnable action) {
        var button = new Button("", glyph(path));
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

    private void pressPin() {
        if (pinPress != null) pinPress.stop();
        var glyph = pin.getGraphic();
        glyph.setScaleX(1);
        glyph.setScaleY(1);
        if (!motionAllowed() || !toolbar.isShowing()) return;
        pinPress = new ScaleTransition(Duration.millis(170), glyph);
        pinPress.setFromX(0.78);
        pinPress.setFromY(0.78);
        pinPress.setToX(1);
        pinPress.setToY(1);
        pinPress.playFromStart();
    }

    private void resetShot() {
        shotReset.stop();
        if (shutter != null) shutter.stop();
        cameraGlyph.setScaleX(1);
        cameraGlyph.setScaleY(1);
        shot.setGraphic(cameraGlyph);
    }

    private void shotSaving() {
        resetShot();
        if (!motionAllowed() || !toolbar.isShowing()) return;
        shutter = new ScaleTransition(Duration.millis(180), cameraGlyph);
        shutter.setFromX(0.62);
        shutter.setFromY(0.62);
        shutter.setToX(1);
        shutter.setToY(1);
        shutter.playFromStart();
    }

    private void shotSaved() {
        resetShot();
        if (owner == null || !toolbar.isShowing()) return;
        var check = new SVGPath();
        check.setContent(CHECK);
        check.getStyleClass().add("glyph");
        check.setStyle("-fx-stroke: -live; -fx-stroke-width: 2.5;");
        shot.setGraphic(check);
        shotReset.playFromStart();
    }

    private void toggleMenu() {
        if (menu.isShowing()) { menu.hide(); return; }
        menu.getItems().clear();
        item(actions.onToggleTop(), actions.topState().getAsBoolean() ? t("mirror.unpin") : t("mirror.pin"));
        if (miniAction != null) item(miniAction, t("mirror.mini"));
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
            item.setDisable(placeholder.isVisible());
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
    private boolean contentProtected;
    private boolean awaitClearFrame;
    private boolean screenLocked;
    private boolean unlockReveal;

    private void pulseDock() {
        if (dockPulse != null) dockPulse.stop();
        strip.setScaleX(dock.isVertical() ? 0.84 : 1.08);
        strip.setScaleY(dock.isVertical() ? 1.08 : 0.84);
        if (!motionAllowed()) { strip.setScaleX(1); strip.setScaleY(1); return; }
        dockPulse = new ScaleTransition(Duration.millis(140), strip);
        dockPulse.setToX(1);
        dockPulse.setToY(1);
        dockPulse.play();
    }

    void setScreenLocked(boolean value) {
        if (screenLocked == value) return;
        screenLocked = value;
        lockClose.stop();
        if (value) {
            unlockReveal = false;
            waiting(placeholder.isVisible() ? waitingKey : null);
            lockArt.setVisible(true);
            shackle.setTranslateY(-5);
            if (motionAllowed()) {
                lockClose.setToY(0);
                lockClose.playFromStart();
            } else shackle.setTranslateY(0);
        }
        else if (contentProtected) waiting(waitingKey);
        else if (waitingKey == null) { unlockReveal = true; videoReady(); }
        else waiting(waitingKey);
    }

    boolean isContentCovered() { return screenLocked || contentProtected || awaitClearFrame; }

    // The renderer reuses one WritableImage until dimensions change. A property
    // change alone cannot confirm that fresh pixels have reached the view.
    void framePresented() {
        if (!awaitClearFrame || contentProtected) return;
        awaitClearFrame = false;
        if (!screenLocked && waitingKey == null) {
            unlockReveal = true;
            videoReady();
        }
    }

    void setContentProtected(boolean value) {
        if (contentProtected == value) return;
        contentProtected = value;
        if (value) {
            awaitClearFrame = true;
            waiting(placeholder.isVisible() ? waitingKey : null);
        }
        else if (waitingKey != null) waiting(waitingKey);
    }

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
        coverFade.stop();
        placeholder.setOpacity(1);
        clearNotice();
        statsDots.active(false);
        waitingKey = key;
        if (screenLocked) key = "mirror.locked";
        else if (contentProtected || awaitClearFrame) key = "mirror.protected";
        lockArt.setVisible(screenLocked);
        latestStats = null;
        String heading = t(key + ".title");
        String explanation = t(key + ".hint");
        state(t(key));
        controls.forEach(button -> button.setDisable(true));
        title.setText(heading);
        hint.setText(explanation);
        sketch.setWaiting(key.equals("mirror.connecting") || key.equals("mirror.retry") || key.equals("mirror.pending"));
        placeholder.setVisible(true);
        display.getChildren().getFirst().setVisible(false);
        connection.pseudoClassStateChanged(PseudoClass.getPseudoClass("live"), false);
        statistics.setText(heading);
    }

    void videoReady() {
        if (contentProtected || screenLocked || awaitClearFrame) {
            waitingKey = null;
            return;
        }
        display.getChildren().getFirst().setVisible(true);
        state(t("mirror.live"));
        if (placeholder.isVisible()) {
            statistics.setText(t("mirror.measuring"));
            statsDots.active(menu.isShowing());
        }
        controls.forEach(button -> button.setDisable(false));
        sketch.stop();
        if (unlockReveal && placeholder.isVisible() && motionAllowed()) {
            coverFade.stop();
            coverFade.setFromValue(1);
            coverFade.setToValue(0);
            coverFade.setOnFinished(e -> {
                placeholder.setVisible(false);
                placeholder.setOpacity(1);
                lockArt.setVisible(false);
            });
            coverFade.play();
        } else {
            placeholder.setVisible(false);
            lockArt.setVisible(false);
        }
        unlockReveal = false;
        connection.pseudoClassStateChanged(PseudoClass.getPseudoClass("live"), true);
    }

    void sessionMessage(String text) {
        if (text.startsWith("FPS ")) {
            if (!placeholder.isVisible()) {
                if (latestStats == null) statsDots.active(false);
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

    private void clearNotice() {
        timeout.stop();
        noticeDots.active(false);
        resetShot();
        toast.setVisible(false);
    }

    void feedback(String key, String message) {
        switch (key) {
            case "mw.init" -> { }
            case "mw.startFail" -> waiting("mirror.start");
            default -> {
                timeout.stop();
                if (key.equals("mw.shotSaving")) shotSaving();
                else if (key.equals("mw.shotSaved")) shotSaved();
                else if (key.equals("mw.shotFail")) resetShot();
                boolean saving = key.equals("mw.shotSaving");
                noticeDots.active(saving || key.equals("mw.rotateSent") || key.equals("mw.connecting"));
                toast.setText(message);
                toast.setVisible(true);
                if (!saving) timeout.playFromStart();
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
        var bounds = desktop(window);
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
        lockClose.stop();
        coverFade.stop();
        if (dockPulse != null) dockPulse.stop();
        sketch.stop();
        clearNotice();
        statsDots.active(false);
        closeToolbar();
    }
}
