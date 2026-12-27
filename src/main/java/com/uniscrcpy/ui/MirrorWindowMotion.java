package com.uniscrcpy.ui;

import javafx.animation.Interpolator;
import javafx.animation.Transition;
import javafx.stage.Stage;
import javafx.util.Duration;

/** Animates only visible window geometry; placement persistence is owned by the caller. */
final class MirrorWindowMotion {
    record Bounds(double x, double y, double width, double height) {
        static Bounds of(Stage stage) {
            return new Bounds(stage.getX(), stage.getY(), stage.getWidth(), stage.getHeight());
        }
    }

    private final Stage stage;
    private Transition motion;
    private Runnable finished;
    private Bounds target;

    MirrorWindowMotion(Stage stage) { this.stage = stage; }

    void stop() {
        if (motion != null) { motion.stop(); motion = null; }
        finished = null;
        target = null;
    }

    void finishNow() {
        if (motion == null) return;
        motion.stop();
        motion = null;
        if (target != null) set(target);
        target = null;
        finish();
    }

    void animate(Bounds from, Bounds to, Runnable completion) {
        stop();
        finished = completion;
        if (!allowed() || !valid(from) || !valid(to) || from.equals(to)) {
            if (valid(to)) set(to);
            finish();
            return;
        }
        target = to;
        set(from);
        // One native resize per pulse. Skip obsolete intermediate sizes under load.
        motion = new Transition() {
            { setCycleDuration(Duration.millis(260)); setInterpolator(Interpolator.EASE_BOTH); }
            @Override protected void interpolate(double t) {
                set(new Bounds(mix(from.x, to.x, t), mix(from.y, to.y, t),
                        mix(from.width, to.width, t), mix(from.height, to.height, t)));
            }
        };
        motion.setOnFinished(e -> { motion = null; target = null; finish(); });
        motion.play();
    }

    private boolean allowed() {
        return stage.isShowing() && stage.isFocused() && !stage.isMaximized() && !stage.isFullScreen()
                && !Boolean.parseBoolean(System.getenv("SCREENMOOR_REDUCE_MOTION"));
    }

    private static boolean valid(Bounds b) {
        return Double.isFinite(b.x) && Double.isFinite(b.y) && Double.isFinite(b.width)
                && Double.isFinite(b.height) && b.width > 0 && b.height > 0;
    }

    private static double mix(double a, double b, double t) { return a + (b - a) * t; }

    private void set(Bounds b) {
        stage.setWidth(b.width);
        stage.setHeight(b.height);
        stage.setX(b.x);
        stage.setY(b.y);
    }

    private void finish() {
        Runnable action = finished;
        finished = null;
        if (action != null) action.run();
    }
}
