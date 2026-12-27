package com.uniscrcpy.ui;

import com.uniscrcpy.adapter.DeviceCaps;
import com.uniscrcpy.util.I18n;
import javafx.animation.PauseTransition;
import javafx.application.Platform;
import javafx.scene.input.MouseEvent;
import javafx.scene.input.MouseButton;
import javafx.scene.input.PickResult;
import javafx.stage.Popup;
import javafx.util.Duration;
import javafx.scene.Node;
import javafx.stage.StageStyle;
import javafx.scene.SnapshotParameters;
import javafx.scene.canvas.Canvas;
import javafx.scene.control.Button;
import javafx.scene.control.ContextMenu;
import javafx.scene.control.Label;
import javafx.scene.control.Labeled;
import javafx.scene.control.Tooltip;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.paint.Color;
import javafx.scene.text.Font;
import javafx.scene.text.FontWeight;
import javafx.scene.text.TextAlignment;
import javafx.scene.transform.Scale;
import javafx.stage.Stage;

import java.awt.image.BufferedImage;
import java.io.File;
import java.util.Map;
import java.util.concurrent.FutureTask;
import javax.imageio.ImageIO;

/** Render real controls using Monocle only. A sample photo stands in for private phone content. */
public final class MirrorCapture {
    private static final File OUT = new File("target/mirror-frames");
    private enum Language { ZH, EN }
    private enum Card { BASE, READY, TYPING }
    private static final Map<String,String> ENGLISH = Map.ofEntries(
            Map.entry("等待画面", "Waiting for video"),
            Map.entry("连接中", "Connecting"),
            Map.entry("正在连接手机", "Connecting to phone"),
            Map.entry("请保持手机解锁", "Keep your phone unlocked"),
            Map.entry("等待中", "Waiting"),
            Map.entry("暂未收到画面", "No video yet"),
            Map.entry("请解锁手机，或切换到其他应用", "Unlock your phone or switch apps"),
            Map.entry("投屏中", "Mirroring"),
            Map.entry("正在统计…", "Calculating…"),
            Map.entry("更多", "More"),
            Map.entry("窗口置顶", "Always on Top"),
            Map.entry("取消置顶", "Turn Off Always on Top"),
            Map.entry("粘贴到手机", "Paste to Phone"),
            Map.entry("输入文字…", "Type Text…"),
            Map.entry("调高音量", "Volume Up"),
            Map.entry("调低音量", "Volume Down"),
            Map.entry("电源键", "Power"),
            Map.entry("关于 ScreenMoor", "About ScreenMoor"),
            Map.entry("结束投屏", "Stop Mirroring"),
            Map.entry("ScreenMoor  ·  基于 uniscrcpy 开发", "ScreenMoor  ·  Built on uniscrcpy"));

    public static void main(String[] args) throws Exception {
        if (!"Monocle".equals(System.getProperty("glass.platform")) ||
                !"Headless".equals(System.getProperty("monocle.platform"))) throw new IllegalStateException("Headless only");
        System.setProperty("headless.geometry", "1600x1280-32");
        var task = new FutureTask<Void>(() -> {
            for (var language : Language.values()) {
                I18n.setLang(language == Language.EN ? I18n.Lang.EN : I18n.Lang.ZH);
                var directory = new File(OUT, language.name().toLowerCase());
                if (!directory.isDirectory() && !directory.mkdirs()) throw new IllegalStateException(directory.toString());
                for (boolean dark : new boolean[]{false, true}) {
                    preview(language, directory, dark, 410, 660);
                    preview(language, directory, dark, 660, 410);
                    preview(language, directory, dark, 320, 520);
                    preview(language, directory, dark, 278, 200);
                }
            }
            return null;
        });
        Platform.startup(() -> {
            Platform.setImplicitExit(false);
            Platform.runLater(task);
        });
        try { task.get(); } finally { Platform.exit(); }
    }

    private static void preview(Language language, File directory, boolean dark, int width, int height) throws Exception {
        var view = new ImageView();
        var pinned = new java.util.concurrent.atomic.AtomicBoolean();
        var closed = new java.util.concurrent.atomic.AtomicBoolean();
        var a = new SideToolbar.Actions(() -> closed.set(true), () -> {}, () -> {}, () -> {}, () -> {}, () -> {}, () -> {}, () -> {}, () -> {}, () -> {}, () -> {},
                () -> {}, () -> pinned.set(!pinned.get()), () -> {}, pinned::get, () -> false);
        var pane = new ScreenMoorMirror(view, a, SideToolbar.menuEntries(a, DeviceCaps.harmony()), dark);
        Stage stage = new Stage();
        stage.setScene(pane.floatingScene(stage, width, height));
        stage.setX(100);
        stage.setY(90);
        stage.show(); // Virtual display, no macOS windows.
        if (stage.getStyle() != StageStyle.DECORATED || !stage.isResizable()
                || stage.getWidth() != width || stage.getHeight() != height)
            throw new AssertionError("Unexpected window decoration or fill");
        String key = (dark ? "dark" : "light") + "-" + width;
        localize(pane, language);
        save(pane, directory, key + "-waiting", width * 2, height * 2, language);
        pane.sessionMessage("已连接设备，但设备侧无画面输出");
        localize(pane, language);
        save(pane, directory, key + "-empty", width * 2, height * 2, language);
        view.setImage(card(width, height, language, Card.BASE));
        pane.sessionMessage("FPS 30 | 解码 180 | 丢帧 0");
        localize(pane, language);
        save(pane, directory, key, width * 2, height * 2, language);
        if (dark && width == 410) {
            view.setImage(card(width, height, language, Card.READY));
            localize(pane, language);
            save(pane, directory, key + "-ready", width * 2, height * 2, language);
            view.setImage(card(width, height, language, Card.TYPING));
            localize(pane, language);
            save(pane, directory, key + "-typing", width * 2, height * 2, language);
            view.setImage(card(width, height, language, Card.BASE));
            pane.about();
            localize(pane, language);
            save(pane, directory, key + "-about", width * 2, height * 2, language);
        }
        var chrome = new java.util.ArrayList<Boolean>();
        var pointer = new java.util.concurrent.atomic.AtomicReference<>(javafx.geometry.Point2D.ZERO);
        pane.bindTitleBar(chrome::add, pointer::get);
        if (visibleBar() != null) throw new AssertionError("Toolbar visible before hover");
        move(pane.display, height / 2);
        if (visibleBar() != null) throw new AssertionError("Toolbar shown in centre");
        move(pane.display, 3);
        waitForPaint(); // Let the floating toolbar finish its reveal before the still capture.
        var bar = visibleBar();
        if (bar == null || !(bar.getScene().getWindow() instanceof Popup popup))
            throw new AssertionError("Missing external toolbar");
        var strip = bar.getParent();
        strip.applyCss();
        strip.layout();
        var frame = bar.localToScreen(bar.getLayoutBounds());
        var video = view.localToScreen(view.getLayoutBounds());
        if (Math.abs(frame.getCenterX() - video.getCenterX()) > 1 || frame.getMaxY() > video.getMinY())
            throw new AssertionError("Toolbar intersects phone or is off centre " + frame + " / " + video);
        save(strip, directory, key + "-toolbar", 0, 0, language);
        var tools = strip.lookupAll(".mirror-tool").stream().filter(Node::isVisible).toList();
        if (tools.size() != (width >= 340 ? 8 : width >= 304 ? 7 : 6)) throw new AssertionError("Missing floating controls");
        for (var tool : tools) {
            var bounds = tool.localToScreen(tool.getBoundsInLocal());
            if (bounds.getMinX() < video.getMinX() || bounds.getMaxX() > video.getMaxX() ||
                    Math.abs(bounds.getCenterY() - frame.getCenterY()) > 1)
                throw new AssertionError("Clipped or uneven floating toolbar " + bounds);
        }
        if (view.getLayoutBounds().getHeight() != height || view.getLayoutBounds().getWidth() != width)
            throw new AssertionError(view.getLayoutBounds());
        move(pane.display, 40);
        if (dark && width == 410 && language == Language.ZH) {
            waitForDismiss();
            pointer.set(new javafx.geometry.Point2D(stage.getX() + 20, stage.getY() + 10));
            pane.display.fireEvent(pointer(pane.display, MouseEvent.MOUSE_EXITED, -1));
            waitForDismiss();
            pointer.set(new javafx.geometry.Point2D(popup.getX() + 80, popup.getY() + popup.getHeight() + 2));
            waitForDismiss();
            if (!popup.isShowing() || !chrome.equals(java.util.List.of(false, true)))
                throw new AssertionError("Flicker while crossing the title bar " + chrome);
            pointer.set(javafx.geometry.Point2D.ZERO);
        }
        if (pane.lookup(".window-title") != null || pane.lookup(".window-light") != null)
            throw new AssertionError("Custom controls cover the phone");
        if (width == 410 || width == 660) {
            waitForPaint();
            write(new javafx.scene.robot.Robot().getScreenCapture(null, 36, 26, width + 128, height + 128),
                    directory, key + "-handle");
            move(pane.display, height / 2);
            strip.fireEvent(pointer(strip, MouseEvent.MOUSE_ENTERED, 10));
            var button = (Button) strip.lookup("#pin");
            for (var side : java.util.List.of(javafx.geometry.Side.RIGHT, javafx.geometry.Side.BOTTOM,
                    javafx.geometry.Side.LEFT, javafx.geometry.Side.TOP)) {
                double x = stage.getX() + switch (side) {
                    case LEFT -> -32;
                    case RIGHT -> width + 32;
                    default -> width / 2;
                };
                double y = stage.getY() + switch (side) {
                    case TOP -> -32;
                    case BOTTOM -> height + 32;
                    default -> height / 2;
                };
                var start = button.localToScreen(button.getLayoutBounds());
                for (var type : java.util.List.of(MouseEvent.MOUSE_PRESSED, MouseEvent.MOUSE_DRAGGED, MouseEvent.MOUSE_RELEASED)) {
                    boolean press = type == MouseEvent.MOUSE_PRESSED;
                    button.fireEvent(new MouseEvent(type, 10, 10, press ? start.getCenterX() : x,
                            press ? start.getCenterY() : y, MouseButton.PRIMARY, 1, false, false, false, false,
                            type != MouseEvent.MOUSE_RELEASED, false, false, false, false, false,
                            new PickResult(button, 10, 10)));
                }
                waitForPaint();
                var rect = bar.localToScreen(bar.getLayoutBounds());
                if (pinned.get() || side.isVertical() != (rect.getWidth() < rect.getHeight())
                        || Math.abs(side.isVertical() ? rect.getCenterX() - x : rect.getCenterY() - y) > 2)
                    throw new AssertionError("Failed drag to " + side + " " + rect);
                int left = side == javafx.geometry.Side.LEFT ? 64 : 0;
                int top = side == javafx.geometry.Side.TOP ? 64 : 0;
                write(new javafx.scene.robot.Robot().getScreenCapture(null, stage.getX() - left,
                        stage.getY() - top, width + (side.isVertical() ? 64 : 0),
                        height + (side.isVertical() ? 0 : 64)), directory, key + "-" + side);
            }
        }
        move(pane.display, height / 2);
        strip.fireEvent(pointer(strip, MouseEvent.MOUSE_ENTERED, 10));
        waitForDismiss();
        if (!popup.isShowing()) throw new AssertionError("Toolbar vanished in use");
        // Monocle only: include both native JavaFX windows in a single virtual-screen capture.
        var shot = new javafx.scene.robot.Robot().getScreenCapture(null, video.getMinX(), popup.getY(),
                width, video.getMaxY() - popup.getY());
        write(shot, directory, key + "-hover");
        var pin = (Button) strip.lookup("#pin");
        pin.fire();
        pane.refreshPin();
        if (!pinned.get() || !pin.getAccessibleText().equals(I18n.t("mirror.unpin")))
            throw new AssertionError("Pin action or label did not update");
        save(strip, directory, key + "-pinned", 0, 0, language);
        pin.fire();
        pane.refreshPin();
        var more = (Button) strip.lookup("#more");
        more.fire();
        strip.fireEvent(pointer(strip, MouseEvent.MOUSE_EXITED, 70));
        waitForDismiss();
        if (!popup.isShowing()) throw new AssertionError("Toolbar vanished with menu open");
        boolean opened = false;
        for (var window : java.util.List.copyOf(javafx.stage.Window.getWindows())) {
            if (window instanceof ContextMenu menu && menu.isShowing()) {
                opened = true;
                if (language == Language.EN)
                    menu.getItems().forEach(item -> {
                        if (item.getText() != null)
                            item.setText(english(item.getText()));
                    });
                var root = menu.getScene().getRoot();
                localize(root, language);
                save(root, directory, key + "-menu", 0, 0, language);
                menu.hide();
            }
        }
        if (!opened) throw new AssertionError("More menu did not open");
        waitForDismiss();
        if (visibleBar() != null || !chrome.equals(java.util.List.of(false, true, false)))
            throw new AssertionError("Title and toolbar did not hide together " + chrome);
        stage.setY(0);
        pane.layout();
        move(pane.display, 2);
        pane.applyCss();
        pane.layout();
        var docked = visibleBar();
        if (docked == null || docked.localToScreen(docked.getLayoutBounds()).intersects(
                view.localToScreen(view.getLayoutBounds())))
            throw new AssertionError("Top-edge fallback overlaps phone");
        save(pane, directory, key + "-edge", width * 2, height * 2, language);
        move(pane.display, height / 2);
        var shortcuts = stage.getScene().getAccelerators();
        shortcuts.get(new javafx.scene.input.KeyCodeCombination(javafx.scene.input.KeyCode.M,
                javafx.scene.input.KeyCombination.SHORTCUT_DOWN)).run();
        if (!stage.isIconified()) throw new AssertionError("Minimise failed");
        stage.setIconified(false);
        shortcuts.get(new javafx.scene.input.KeyCodeCombination(javafx.scene.input.KeyCode.W,
                javafx.scene.input.KeyCombination.SHORTCUT_DOWN)).run();
        if (!closed.get()) throw new AssertionError("Close failed");
        pane.dispose();
        pane.layout();
        if (visibleBar() != null || pane.display.getHeight() != height)
            throw new AssertionError("Toolbar did not release the viewport");
        var touches = new java.util.concurrent.atomic.AtomicInteger();
        view.setOnMousePressed(e -> touches.incrementAndGet());
        view.setOnMouseDragged(e -> touches.incrementAndGet());
        view.setOnMouseReleased(e -> touches.incrementAndGet());
        gesture(view, 100, 100, false);
        if (touches.get() != 3 || stage.getX() != 100) throw new AssertionError("Phone gesture intercepted");
        gesture(view, 96, 10, false);
        gesture(view, width - 10, height - 10, false);
        if (touches.get() != 9 || stage.getX() != 100) throw new AssertionError("Phone edge gesture intercepted");
        gesture(view, 100, 100, true);
        if (stage.getX() != 90 || touches.get() != 9) throw new AssertionError("Window move leaked to phone");
        stage.hide();
        System.out.println(key + " exact video bounds verified");
    }

    private static void gesture(Node node, double x, double y, boolean alt) {
        for (var type : java.util.List.of(MouseEvent.MOUSE_PRESSED, MouseEvent.MOUSE_DRAGGED, MouseEvent.MOUSE_RELEASED)) {
            boolean press = type == MouseEvent.MOUSE_PRESSED;
            node.fireEvent(new MouseEvent(type, x, y, press ? x : x - 10, press ? y : y - 10, MouseButton.PRIMARY, 1,
                    false, false, alt && press, false, type != MouseEvent.MOUSE_RELEASED, false, false,
                    false, false, false, new PickResult(node, x, y)));
        }
    }

    private static Node visibleBar() {
        for (var window : javafx.stage.Window.getWindows()) {
            var bar = window.getScene().lookup(".mirror-topbar");
            if (window.isShowing() && bar != null) return bar;
        }
        return null;
    }

    private static MouseEvent pointer(Node node, javafx.event.EventType<MouseEvent> type, double y) {
        return new MouseEvent(type, 100, y, 100, y, MouseButton.NONE, 0,
                false, false, false, false, false, false, false, false, false, false,
                new PickResult(node, 100, y));
    }

    private static void move(Node node, double y) {
        node.fireEvent(pointer(node, MouseEvent.MOUSE_MOVED, y));
    }

    private static void waitForDismiss() { waitMillis(700); }

    private static void waitForPaint() { waitMillis(100); }

    private static void waitMillis(int millis) {
        var delay = new PauseTransition(Duration.millis(millis));
        delay.setOnFinished(e -> Platform.exitNestedEventLoop(delay, null));
        delay.play();
        Platform.enterNestedEventLoop(delay);
    }

    private static void localize(javafx.scene.Parent root, Language language) {
        if (language != Language.EN) return;
        for (Node node : root.lookupAll("*")) {
            if (node instanceof Labeled label) {
                if (label.getText() != null && !label.textProperty().isBound())
                    label.setText(english(label.getText()));
                Tooltip tip = label.getTooltip();
                if (tip != null) tip.setText(english(tip.getText()));
            }
        }
    }

    private static String english(String text) {
        if (text == null) return null;
        return ENGLISH.getOrDefault(text, text).replace("解码", "Decoded").replace("丢帧", "Dropped");
    }

    private static void save(javafx.scene.Parent root, File directory, String name, int expectedWidth,
                             int expectedHeight, Language language) throws Exception {
        root.applyCss();
        root.layout();
        if (language == Language.EN) for (Node node : root.lookupAll("*")) {
            if (node instanceof Labeled label && label.getText() != null && label.getText().matches(".*[\\p{IsHan}].*"))
                throw new AssertionError("Untranslated label in " + name + ": " + label.getText());
        }
        SnapshotParameters options = new SnapshotParameters();
        options.setTransform(new Scale(2,2));
        options.setFill(Color.TRANSPARENT);
        var pixels = root.snapshot(options, null);
        if (root instanceof ScreenMoorMirror && !name.endsWith("-edge")) {
            var reader = pixels.getPixelReader();
            if (reader.getColor(0, 0).getOpacity() != 1 ||
                    reader.getColor(expectedWidth / 2, 2).getOpacity() != 1)
                throw new AssertionError("Expected opaque content up to the native frame: " + name);
        }
        int w = (int) pixels.getWidth(), h = (int) pixels.getHeight();
        if ((expectedWidth > 0 && w != expectedWidth) || (expectedHeight > 0 && h != expectedHeight))
            throw new AssertionError(name + " dimensions: " + w + "x" + h);
        for (Node node : root.lookupAll(".heading, .hint, .connection, .readout, .notice")) {
            if (!node.isVisible()) continue;
            var bounds = node.localToScene(node.getBoundsInLocal());
            if (bounds.getMinX() < -1 || bounds.getMaxX() > root.getLayoutBounds().getWidth() + 1 ||
                    bounds.getMinY() < -1 || bounds.getMaxY() > root.getLayoutBounds().getHeight() + 1)
                throw new AssertionError("Clipped text in " + name + ": " + bounds);
        }
        write(pixels, directory, name);
    }

    private static void write(Image pixels, File directory, String name) throws Exception {
        int w = (int) pixels.getWidth(), h = (int) pixels.getHeight();
        BufferedImage png = new BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB);
        int[] rgb = new int[w*h];
        pixels.getPixelReader().getPixels(0, 0, w, h, javafx.scene.image.PixelFormat.getIntArgbInstance(), rgb, 0, w);
        png.setRGB(0, 0, w, h, rgb, 0, w);
        ImageIO.write(png, "png", new File(directory, name + ".png"));
    }

    private static Image card(int w, int h, Language language, Card state) {
        var art = new Image(new File("docs/media/usb-cat.png").toURI().toString());
        if (art.isError() || art.getWidth() <= 0 || art.getWidth() != art.getHeight())
            throw new IllegalStateException("Missing or invalid demo artwork", art.getException());
        Canvas canvas = new Canvas(w*2, h*2);
        var g = canvas.getGraphicsContext2D();
        g.scale(2, 2);
        g.setFill(Color.WHITE);
        g.fillRect(0, 0, w, h);
        // Reserve space below for the sample label and at right for the landscape menu.
        boolean landscapeMenu = w >= 600 && w > h;
        double side = Math.min(w, h - (state == Card.BASE ? 24 : 130));
        double center = landscapeMenu ? (w - 180) / 2.0 : w / 2.0;
        g.drawImage(art, center - side/2, (h - side - (h > w ? (state == Card.BASE ? 0 : 30) : 22))/2, side, side);
        g.setFill(Color.web("#181818"));
        if (h > w) {
            g.setFont(Font.font("System", FontWeight.SEMI_BOLD, 15));
            g.fillText("9:41", 24, 27);
            for (int i = 0; i < 4; i++)
                g.fillRoundRect(w-78+i*5, 21-i*2.5, 3.5, 4+i*2.5, 1.5, 1.5);
            g.fillRoundRect(w-50, 13, 24, 12, 3.5, 3.5);
            g.fillRoundRect(w-25, 16.5, 2, 5, 2, 2);
            g.setFill(Color.WHITE);
            g.fillPolygon(new double[]{w-36.5,w-42,w-38.5,w-39.5,w-34,w-37.5},
                          new double[]{14,19.7,19.7,24,18.3,18.3}, 6);
        }
        g.setFill(Color.web("#797976"));
        g.setFont(Font.font("PingFang SC Regular", 12));
        g.setTextAlign(TextAlignment.CENTER);
        if (state != Card.BASE && h > w) {
            double x = 30, y = h - 90, boxWidth = w - 60;
            g.setFill(Color.web("#f3f3f0"));
            g.fillRoundRect(x, y, boxWidth, 50, 12, 12);
            g.setFill(Color.web("#31312f"));
            g.setFont(Font.font("PingFang SC Regular", 15));
            g.setTextAlign(TextAlignment.LEFT);
            g.fillText(state == Card.TYPING ? language == Language.ZH ? "周六见！" : "See you Saturday!" :
                    language == Language.ZH ? "从 Mac 输入文字…" : "Type from your Mac…", x + 16, y + 31);
            g.setFill(Color.web("#2d8063"));
            g.fillOval(x + boxWidth - 39, y + 10, 30, 30);
            g.setFill(Color.WHITE);
            g.fillText("↑", x + boxWidth - 32, y + 32);
            g.setTextAlign(TextAlignment.CENTER);
        }
        g.setFill(Color.web("#797976"));
        g.setFont(Font.font("PingFang SC Regular", 12));
        g.setTextAlign(TextAlignment.CENTER);
        g.fillText(language == Language.ZH ? "演示画面" : "Demo screen", w/2.0, h - (h > w ? 24 : 10));
        if (h > w) {
            g.setFill(Color.web("#222222"));
            g.fillRoundRect((w-108)/2.0, h-11, 108, 4, 4, 4);
        }
        return canvas.snapshot(null, null);
    }
}
