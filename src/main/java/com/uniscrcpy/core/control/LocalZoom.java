package com.uniscrcpy.core.control;

import javafx.geometry.Bounds;
import javafx.scene.Scene;
import javafx.scene.Node;
import javafx.scene.image.ImageView;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyCodeCombination;
import javafx.scene.input.KeyCombination;
import javafx.scene.input.MouseButton;
import javafx.scene.input.MouseEvent;
import javafx.scene.layout.StackPane;
import javafx.scene.shape.Rectangle;

/** Mac-side magnification for single-touch device channels. ImageView event coordinates stay local. */
public final class LocalZoom {
    private final ImageView image;
    private double scale = 1;
    private double lastX, lastY;
    private boolean panning;
    private boolean zooming;
    private final StackPane viewport;
    private final Node originalClip;

    public LocalZoom(ImageView image, Scene scene, Runnable changed) {
        this(image, scene, changed, () -> { });
    }

    public LocalZoom(ImageView image, Scene scene, Runnable changed, Runnable onBegin) {
        this.image = image;
        viewport = image.getParent() instanceof StackPane pane ? pane : null;
        originalClip = viewport == null ? null : viewport.getClip();
        image.addEventFilter(javafx.scene.input.ZoomEvent.ZOOM_STARTED, e -> {
            zooming = true;
            onBegin.run();
            e.consume();
        });
        image.addEventFilter(javafx.scene.input.ZoomEvent.ZOOM_FINISHED, e -> {
            zooming = false;
            e.consume();
        });
        image.addEventFilter(javafx.scene.input.ZoomEvent.ZOOM, e -> {
            if (!Double.isFinite(e.getZoomFactor()) || e.getZoomFactor() <= 0) return;
            zoom(e.getZoomFactor(), e.getX(), e.getY());
            changed.run();
            e.consume();
        });
        image.addEventFilter(MouseEvent.MOUSE_PRESSED, e -> {
            if (scale <= 1 || !e.isShiftDown() || e.getButton() != MouseButton.PRIMARY) return;
            panning = true;
            lastX = e.getSceneX();
            lastY = e.getSceneY();
            e.consume();
        });
        image.addEventFilter(MouseEvent.MOUSE_DRAGGED, e -> {
            if (!panning) return;
            image.setTranslateX(clampPan(image.getTranslateX() + e.getSceneX() - lastX,
                    image.getLayoutBounds().getWidth()));
            image.setTranslateY(clampPan(image.getTranslateY() + e.getSceneY() - lastY,
                    image.getLayoutBounds().getHeight()));
            lastX = e.getSceneX();
            lastY = e.getSceneY();
            e.consume();
        });
        image.addEventFilter(MouseEvent.MOUSE_RELEASED, e -> {
            if (!panning) return;
            panning = false;
            e.consume();
        });
        scene.getAccelerators().put(new KeyCodeCombination(KeyCode.DIGIT0, KeyCombination.SHORTCUT_DOWN),
                () -> { reset(); changed.run(); });
    }

    public void zoom(double factor, double x, double y) {
        double next = Math.clamp(scale * factor, 1, 3);
        Bounds b = image.getLayoutBounds();
        image.setTranslateX(clampPan(image.getTranslateX() - (x - b.getWidth() / 2) * (next - scale),
                b.getWidth(), next));
        image.setTranslateY(clampPan(image.getTranslateY() - (y - b.getHeight() / 2) * (next - scale),
                b.getHeight(), next));
        scale = next;
        image.setScaleX(scale);
        image.setScaleY(scale);
        if (viewport != null) {
            if (scale > 1 && viewport.getClip() == originalClip) {
                Rectangle clip = new Rectangle();
                clip.widthProperty().bind(viewport.widthProperty());
                clip.heightProperty().bind(viewport.heightProperty());
                viewport.setClip(clip);
            } else if (scale == 1) {
                viewport.setClip(originalClip);
            }
        }
    }

    private double clampPan(double value, double length) { return clampPan(value, length, scale); }

    private static double clampPan(double value, double length, double zoom) {
        double limit = Math.max(0, (zoom - 1) * length / 2);
        return Math.clamp(value, -limit, limit);
    }

    public void reset() {
        panning = false;
        zooming = false;
        scale = 1;
        image.setScaleX(1);
        image.setScaleY(1);
        image.setTranslateX(0);
        image.setTranslateY(0);
        if (viewport != null) viewport.setClip(originalClip);
    }

    public double scale() { return scale; }
    public boolean isZooming() { return zooming; }
}
