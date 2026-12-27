package com.uniscrcpy.ui;

import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.control.Button;
import javafx.scene.layout.StackPane;
import javafx.stage.Screen;
import javafx.stage.Stage;

import static com.uniscrcpy.util.I18n.t;

/** A visible way back from the always-on-top mini viewer. */
final class MirrorMiniOverlay {
    private final StackPane display;
    final Button restore = new Button(t("mw.miniRestore"));
    private boolean mini;

    MirrorMiniOverlay(StackPane display, Runnable action) {
        this.display = display;
        restore.setOnAction(e -> action.run());
        restore.setStyle("-fx-background-color: #20232bee; -fx-text-fill: white; "
                + "-fx-background-radius: 9; -fx-padding: 7 10;");
        restore.managedProperty().bind(restore.visibleProperty());
        restore.setVisible(false);
        StackPane.setAlignment(restore, Pos.TOP_RIGHT);
        StackPane.setMargin(restore, new Insets(12));
        display.getChildren().add(restore);
        display.addEventHandler(javafx.scene.input.MouseEvent.MOUSE_ENTERED, e -> showOnHover());
        display.addEventHandler(javafx.scene.input.MouseEvent.MOUSE_MOVED, e -> showOnHover());
        display.addEventHandler(javafx.scene.input.MouseEvent.MOUSE_EXITED, e -> restore.setVisible(false));
    }

    void setMini(boolean mini) {
        this.mini = mini;
        restore.setVisible(false);
    }

    private void showOnHover() { if (mini) restore.setVisible(true); }

    static void snapToEdge(Stage stage) {
        var screens = Screen.getScreensForRectangle(stage.getX(), stage.getY(),
                stage.getWidth(), stage.getHeight());
        var b = (screens.isEmpty() ? Screen.getPrimary() : screens.getFirst()).getVisualBounds();
        double left = b.getMinX() + 12;
        double right = b.getMaxX() - stage.getWidth() - 12;
        double top = b.getMinY() + 12;
        double bottom = b.getMaxY() - stage.getHeight() - 12;
        double x = Math.clamp(stage.getX(), left, Math.max(left, right));
        double y = Math.clamp(stage.getY(), top, Math.max(top, bottom));
        double dx = Math.min(Math.abs(x - left), Math.abs(x - right));
        double dy = Math.min(Math.abs(y - top), Math.abs(y - bottom));
        if (dx <= dy) stage.setX(Math.abs(x - left) <= Math.abs(x - right) ? left : right);
        else stage.setY(Math.abs(y - top) <= Math.abs(y - bottom) ? top : bottom);
        MirrorWindow.clampIntoVisualBounds(stage);
    }

    void dispose() { restore.setVisible(false); display.getChildren().remove(restore); }
}
