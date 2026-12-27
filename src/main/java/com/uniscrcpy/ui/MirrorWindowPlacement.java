package com.uniscrcpy.ui;

import javafx.animation.PauseTransition;
import javafx.geometry.Rectangle2D;
import javafx.stage.Screen;
import javafx.stage.Stage;
import javafx.util.Duration;

import java.util.prefs.Preferences;

/** Stores separate portrait and landscape placements without device identifiers. */
final class MirrorWindowPlacement {
    private final Stage stage;
    private final ScreenMoorMirror mirror;
    private final Preferences store;
    private final PauseTransition debounce = new PauseTransition(Duration.millis(400));
    private boolean landscape;
    private boolean orientationKnown;
    private boolean applying;
    private boolean suspended;

    MirrorWindowPlacement(Stage stage, ScreenMoorMirror mirror) {
        this(stage, mirror, Preferences.userRoot().node("screenmoor/mirror/window"));
    }

    MirrorWindowPlacement(Stage stage, ScreenMoorMirror mirror, Preferences store) {
        this.stage = stage;
        this.mirror = mirror;
        this.store = store;
        debounce.setOnFinished(e -> save());
        var changed = (javafx.beans.InvalidationListener) observable -> {
            if (orientationKnown && !applying && !suspended) debounce.playFromStart();
        };
        stage.xProperty().addListener(changed);
        stage.yProperty().addListener(changed);
        stage.widthProperty().addListener(changed);
        stage.heightProperty().addListener(changed);
    }

    void orientation(boolean next) {
        debounce.stop();
        landscape = next;
        orientationKnown = true;
        restore();
    }

    void suspend(boolean value) {
        if (value) save();
        suspended = value;
        debounce.stop();
    }

    void save() {
        // The waiting window has no orientation. Toolbar close arrives via onHidden.
        if (!orientationKnown || applying || suspended || stage.isMaximized() || stage.isFullScreen()) return;
        String key = key();
        double x = stage.getX(), y = stage.getY(), w = stage.getWidth(), h = stage.getHeight();
        if (!(Double.isFinite(x) && Double.isFinite(y) && w >= 180 && h >= 180)) return;
        store.putDouble(key + ".x", x);
        store.putDouble(key + ".y", y);
        store.putDouble(key + ".w", w);
        store.putDouble(key + ".h", h);
        if (mirror != null) {
            var toolbar = mirror.toolbarPlacement();
            store.put(key + ".dock", toolbar.side().name());
            store.putDouble(key + ".position", toolbar.position());
        }
    }

    void restore() {
        if (!orientationKnown) return;
        String key = key();
        double w = store.getDouble(key + ".w", 0);
        double h = store.getDouble(key + ".h", 0);
        if (w <= 0 || h <= 0) {
            if (mirror != null) mirror.setToolbarPlacement(javafx.geometry.Side.TOP, 0.5);
            return;
        }
        applying = true;
        try {
            Rectangle2D bounds = screenFor(store.getDouble(key + ".x", stage.getX()),
                    store.getDouble(key + ".y", stage.getY()));
            stage.setWidth(Math.min(Math.max(w, stage.getMinWidth()), bounds.getWidth()));
            stage.setHeight(Math.min(Math.max(h, stage.getMinHeight()), bounds.getHeight()));
            stage.setX(store.getDouble(key + ".x", stage.getX()));
            stage.setY(store.getDouble(key + ".y", stage.getY()));
            MirrorWindow.clampIntoVisualBounds(stage);
            if (mirror != null) {
                try {
                    var side = javafx.geometry.Side.valueOf(store.get(key + ".dock", "TOP"));
                    mirror.setToolbarPlacement(side, store.getDouble(key + ".position", 0.5));
                } catch (IllegalArgumentException ignored) { /* obsolete preference */ }
            }
        } finally {
            applying = false;
        }
    }

    private Rectangle2D screenFor(double x, double y) {
        var screens = Screen.getScreensForRectangle(x, y, 1, 1);
        return (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
    }

    private String key() { return landscape ? "landscape" : "portrait"; }

    void dispose() {
        debounce.stop();
        save();
        orientationKnown = false;
    }
}
