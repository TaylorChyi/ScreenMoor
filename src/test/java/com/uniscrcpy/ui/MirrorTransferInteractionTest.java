package com.uniscrcpy.ui;

import com.uniscrcpy.adapter.TextChannel;
import com.uniscrcpy.core.control.KeyInputForwarder;
import com.uniscrcpy.util.I18n;
import javafx.application.Platform;
import javafx.css.PseudoClass;
import javafx.scene.Scene;
import javafx.scene.SnapshotParameters;
import javafx.scene.control.Button;
import javafx.scene.control.CheckBox;
import javafx.scene.control.Label;
import javafx.scene.control.ScrollPane;
import javafx.scene.control.TextArea;
import javafx.scene.control.TextField;
import javafx.scene.input.InputMethodEvent;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyEvent;
import javafx.scene.image.Image;
import javafx.scene.image.ImageView;
import javafx.scene.image.WritableImage;
import javafx.scene.layout.StackPane;
import javafx.stage.Screen;
import javafx.stage.Stage;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.awt.image.BufferedImage;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

class MirrorTransferInteractionTest {
    @TempDir Path folder;

    private static void onMirror(int width, int height, java.util.function.Consumer<StackPane> check)
            throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        var task = new FutureTask<Void>(() -> {
            Stage stage = new Stage();
            var host = new StackPane();
            host.getStyleClass().add("mirror");
            host.getStylesheets().add(ScreenMoorMirror.STYLE);
            stage.setScene(new Scene(host, width, height));
            var initial = I18n.lang();
            try {
                stage.show();
                check.accept(host);
            } finally {
                I18n.setLang(initial);
                stage.hide();
            }
            return null;
        });
        Platform.runLater(task);
        task.get(20, TimeUnit.SECONDS);
    }

    private static Button action(StackPane host, String id) {
        return (Button) host.lookup("#conflict" + id);
    }

    @Test void conflictRepliesOnceAndStaleClearDoesNotDismissNextToken() throws Exception {
        onMirror(282, 520, host -> {
            var replies = new java.util.ArrayList<String>();
            var conflict = new MirrorTransferConflict(host, replies::add);
            conflict.show(11, "example.jpg", true, (decision, all) -> replies.add(decision + all));
            host.applyCss(); host.layout();
            assertThat(host.lookup(".text-field")).isNull();
            var keep = action(host, "Keep");
            ((CheckBox) host.lookup(".check-box")).fire();
            assertThat(action(host, "Rename").isDisabled()).isTrue();
            keep.fire();
            keep.fire();
            assertThat(replies).containsExactly("keeptrue");
            conflict.show(12, "another.jpg", false, (decision, all) -> replies.add(decision));
            host.applyCss(); host.layout();
            assertThat(host.lookup(".check-box").isVisible()).isFalse();
            keep.fire();
            conflict.clear(11);
            assertThat(conflict.isShowing()).isTrue();
            action(host, "Later").fire();
            assertThat(replies).containsExactly("keeptrue", I18n.t("mw.conflictInWorkspace"));
            assertThat(host.getChildren()).isEmpty();
            for (int i = 0; i < 100; i++) {
                conflict.show(20 + i, "x", false, (decision, all) -> replies.add(decision));
                assertThat(host.getChildren()).hasSize(2);
            }
            conflict.clear(119);
            assertThat(host.getChildren()).isEmpty();
            assertThat(replies).hasSize(2);
        });
    }

    @Test void saveAsValidatesAndKeepsLocalTypingOutOfPhoneSession() throws Exception {
        onMirror(282, 520, host -> {
            var replies = new java.util.ArrayList<String>();
            var conflict = new MirrorTransferConflict(host, replies::add);
            var activities = new AtomicInteger();
            var text = (TextChannel) java.lang.reflect.Proxy.newProxyInstance(
                    TextChannel.class.getClassLoader(), new Class<?>[]{TextChannel.class},
                    (proxy, method, args) -> { replies.add("phone:" + args[0]); return null; });
            var keys = new KeyInputForwarder(null, text, null);
            keys.setActivityHook(activities::incrementAndGet);
            keys.attach(host.getScene(), () -> !conflict.isShowing());
            conflict.show(1, "example.jpg", true, (decision, all) -> replies.add(decision + all));
            host.applyCss(); host.layout();
            action(host, "Rename").fire();
            host.applyCss(); host.layout();
            var field = (TextField) host.lookup(".text-field");
            assertThat(field.getSelectedText()).isEqualTo("example 2");
            assertThat(field.getText()).isEqualTo("example 2.jpg");
            field.fireEvent(new KeyEvent(KeyEvent.KEY_TYPED, "a", "", KeyCode.UNDEFINED,
                    false, false, false, false));
            field.fireEvent(new InputMethodEvent(InputMethodEvent.INPUT_METHOD_TEXT_CHANGED, List.of(), "相片", 0));
            field.fireEvent(new KeyEvent(KeyEvent.KEY_PRESSED, "", "", KeyCode.LEFT,
                    false, false, false, false));
            assertThat(activities.get()).isZero();
            assertThat(replies).isEmpty();
            var save = action(host, "Save");
            for (String invalid : List.of("../bad", ".hidden", "bad:name", "example.jpg", "照".repeat(86))) {
                field.setText(invalid);
                assertThat(save.isDisabled()).isTrue();
                assertThat(host.lookup(".conflict-error").isVisible()).isTrue();
            }
            assertThat(MirrorTransferConflict.validName("bad\nname")).isFalse();
            action(host, "Cancel").fire();
            assertThat(replies).isEmpty();
            action(host, "Rename").fire();
            field.setText("新照片.jpg");
            assertThat(save.isDisabled()).isFalse();
            save.fire();
            assertThat(replies).containsExactly("name:新照片.jpgfalse");
            host.fireEvent(new InputMethodEvent(InputMethodEvent.INPUT_METHOD_TEXT_CHANGED, List.of(), "恢复", 0));
            assertThat(activities.get()).isEqualTo(1);
            assertThat(replies).endsWith("phone:恢复");
        });
    }

    @Test void conflictFitsBothThemesAndNarrowScreensWithoutLosingActions() throws Exception {
        onMirror(278, 205, host -> {
            var conflict = new MirrorTransferConflict(host, ignored -> {});
            for (var language : I18n.Lang.values()) {
                I18n.setLang(language);
                conflict.show(1, "Long ".repeat(30) + "photo.jpg", true, (decision, all) -> {});
                for (boolean dark : List.of(false, true)) {
                    host.pseudoClassStateChanged(PseudoClass.getPseudoClass("dark"), dark);
                    for (int width : List.of(278, 180, 278)) {
                        host.resize(width, width == 180 ? 160 : 205);
                        host.applyCss(); host.layout(); host.applyCss(); host.layout();
                        var panel = (ScrollPane) host.lookup(".conflict-sheet");
                        assertThat(panel.getWidth()).isLessThanOrEqualTo(width - 24.0);
                        assertThat(panel.getHeight()).isLessThanOrEqualTo(host.getHeight() - 20);
                        var title = (Label) host.lookup(".conflict-title");
                        assertThat(title.getWidth()).isGreaterThanOrEqualTo(title.prefWidth(-1) - 1);
                        for (var id : List.of("Skip", "Keep", "Rename", "Stop", "Later")) {
                            var button = action(host, id);
                            assertThat(button.getWidth()).as(id).isGreaterThanOrEqualTo(button.prefWidth(-1) - 1);
                        }
                        if (width == 180) {
                            panel.setVvalue(1);
                            panel.layout();
                            // The scroll offset lives on the viewport's intermediate content pane.
                            var stop = action(host, "Stop");
                            var bounds = stop.localToScene(stop.getLayoutBounds());
                            var viewport = panel.localToScene(panel.getLayoutBounds());
                            assertThat(bounds.getMaxY()).isLessThanOrEqualTo(viewport.getMaxY());
                            assertThat(bounds.getMinY()).isGreaterThanOrEqualTo(viewport.getMinY());
                            panel.setVvalue(0);
                        }
                    }
                }
                conflict.dispose();
            }
        });
    }

    @Test void textComposerWaitsForCompletionAndProtectsTheNextDraft() throws Exception {
        onMirror(432, 234, host -> {
            var submissions = new java.util.ArrayList<String>();
            var replies = new java.util.ArrayList<java.util.function.Consumer<Boolean>>();
            for (var language : I18n.Lang.values()) {
                I18n.setLang(language);
                var scene = MirrorWindow.textInputScene(language == I18n.Lang.EN, (text, done) -> {
                    submissions.add(text);
                    replies.add(done);
                });
                submissions.clear();
                replies.clear();
                ((Stage) host.getScene().getWindow()).setScene(scene);
                var editor = (TextArea) scene.lookup(".text-area");
                var send = (Button) scene.lookup(".compose-send");
                assertThat(send.isDisabled()).isTrue();
                editor.setText("第一行");
                editor.end();
                editor.fireEvent(new KeyEvent(KeyEvent.KEY_PRESSED, "", "", KeyCode.ENTER, true, false, false, false));
                editor.appendText("第二行");
                assertThat(editor.getText()).isEqualTo("第一行\n第二行");
                assertThat(submissions).isEmpty();
                editor.fireEvent(new KeyEvent(KeyEvent.KEY_PRESSED, "", "", KeyCode.ENTER, false, false, false, false));
                assertThat(send.isDisabled()).isTrue();
                editor.appendText("草稿");
                send.fire();
                assertThat(submissions).containsExactly("第一行\n第二行");
                replies.getFirst().accept(true);
                assertThat(editor.getText()).isEqualTo("草稿");
                send.fire();
                replies.getLast().accept(false);
                assertThat(editor.getText()).isEqualTo("草稿");
                assertThat(send.isDisabled()).isFalse();
                editor.setText("a long line of text\n".repeat(500));
                editor.end();
                var root = scene.getRoot();
                root.resize(320, 190);
                root.applyCss(); root.layout();
                assertThat(send.localToScene(send.getLayoutBounds()).getMaxY()).isLessThanOrEqualTo(190);
                assertThat(editor.getHeight()).isGreaterThan(40);
                ((Stage) scene.getWindow()).setScene(host.getScene());
            }
        });
    }

    @Test void dropTargetsAndShotActionsFitBothThemesAndMiniSize() throws Exception {
        Path image = folder.resolve("mini.png");
        javax.imageio.ImageIO.write(new BufferedImage(8, 24, BufferedImage.TYPE_INT_RGB), "png", image.toFile());
        onMirror(282, 520, host -> {
            var scene = host.getScene();
            var stage = (Stage) scene.getWindow();
            for (var lang : I18n.Lang.values()) {
                I18n.setLang(lang);
                var drop = new MirrorFileDrop(stage, scene, host, () -> null, ignored -> {});
                drop.preview(List.of(image.toFile()));
                var left = (Label) drop.imageZones.getChildren().getFirst();
                var right = (Label) drop.imageZones.getChildren().getLast();
                var selected = PseudoClass.getPseudoClass("selected");
                for (var dark : List.of(false, true)) {
                    host.pseudoClassStateChanged(PseudoClass.getPseudoClass("dark"), dark);
                    for (int width : List.of(282, 180, 282)) {
                        host.resize(width, width == 180 ? 160 : 520);
                        host.applyCss(); host.layout(); host.applyCss(); host.layout();
                        assertThat(left.getWidth()).isCloseTo(right.getWidth(), org.assertj.core.data.Offset.offset(1.0));
                        assertThat(right.getText()).isEqualTo(I18n.t(width == 180 ? "mw.dropAlbumShort" : "mw.dropToAlbum"));
                        drop.selectZone(scene.getWidth() / 2);
                        assertThat(right.getPseudoClassStates()).contains(selected);
                        assertThat(left.getPseudoClassStates()).doesNotContain(selected);
                        drop.selectZone(0);
                        assertThat(left.getPseudoClassStates()).contains(selected);
                        assertThat(right.getPseudoClassStates()).doesNotContain(selected);
                    }
                }
                drop.dispose();
                for (int i = 0; i < 8; i++) {
                    var card = new MirrorShotPreview(host, stage, image, ignored -> {}, ignored -> false);
                    host.resize(180, 160);
                    host.applyCss(); host.layout(); host.applyCss(); host.layout();
                    assertThat(host.lookupAll(".shot-action")).hasSize(2);
                    for (var node : host.lookupAll(".button")) {
                        var bounds = node.localToScene(node.getLayoutBounds());
                        assertThat(bounds.getMinX()).isPositive();
                        assertThat(bounds.getMaxX()).isLessThanOrEqualTo(180);
                        assertThat(bounds.getMaxY()).isLessThanOrEqualTo(160);
                        assertThat(MirrorShotPreview.contains(node)).isTrue();
                    }
                    ((Button) host.lookup(".shot-close")).fire();
                    card.dispose();
                    assertThat(host.getChildren()).isEmpty();
                }
            }
        });
    }

    @Test void imageZonesAndMiniRestoreKeepTargetsVisible() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        Path image = folder.resolve("sample.png");
        BufferedImage sample = new BufferedImage(16, 16, BufferedImage.TYPE_INT_RGB);
        javax.imageio.ImageIO.write(sample, "png", image.toFile());
        var task = new FutureTask<Void>(() -> {
            Stage stage = new Stage();
            StackPane host = new StackPane();
            host.getStyleClass().add("mirror");
            host.getStylesheets().add(ScreenMoorMirror.STYLE);
            stage.setScene(new Scene(host, 320, 500));
            stage.show();
            var drop = new MirrorFileDrop(stage, stage.getScene(), host,
                    () -> (paths, album) -> {}, ignored -> {});
            var mini = new MirrorMiniOverlay(host, () -> {});
            try {
                drop.preview(List.of(image.toFile()));
                host.applyCss(); host.layout();
                assertThat(drop.imageZones.isVisible()).isTrue();
                assertThat(drop.imageZones.getWidth()).isGreaterThan(0);
                assertThat(((javafx.scene.control.Label) drop.imageZones.getChildren().get(1)).getText())
                        .contains("ScreenMoor");
                assertThat(MirrorFileDrop.albumAt(80, 320)).isFalse();
                assertThat(MirrorFileDrop.albumAt(250, 320)).isTrue();
                review(host, "mirror-image-zones.png");
                drop.dispose();
                mini.setMini(true);
                host.fireEvent(new javafx.scene.input.MouseEvent(javafx.scene.input.MouseEvent.MOUSE_MOVED,
                        20, 20, 20, 20, javafx.scene.input.MouseButton.NONE, 0,
                        false, false, false, false, false, false, false, false, false, false,
                        new javafx.scene.input.PickResult(host, 20, 20)));
                assertThat(mini.restore.isVisible()).isTrue();
                review(host, "mirror-mini-restore.png");
                var bounds = Screen.getPrimary().getVisualBounds();
                stage.setX(bounds.getMinX() + bounds.getWidth() / 2);
                stage.setY(bounds.getMinY() + 15);
                MirrorMiniOverlay.snapToEdge(stage);
                assertThat(stage.getY()).isCloseTo(bounds.getMinY() + 12,
                        org.assertj.core.data.Offset.offset(2.0));
            } finally {
                mini.dispose();
                drop.dispose();
                stage.hide();
            }
            return null;
        });
        Platform.runLater(task);
        task.get(15, TimeUnit.SECONDS);
    }

    @Test void screenshotCopyDecodesInBackgroundWithoutTouchingSystemClipboard() throws Exception {
        SideToolbarTest.initToolkit();
        Platform.setImplicitExit(false);
        Path image = folder.resolve("copy.png");
        javax.imageio.ImageIO.write(new BufferedImage(32, 32, BufferedImage.TYPE_INT_RGB),
                "png", image.toFile());
        var copied = new java.util.concurrent.CompletableFuture<Boolean>();
        var stage = new java.util.concurrent.atomic.AtomicReference<Stage>();
        var preview = new java.util.concurrent.atomic.AtomicReference<MirrorShotPreview>();
        var started = new FutureTask<Void>(() -> {
            Stage window = new Stage();
            StackPane host = new StackPane();
            window.setScene(new Scene(host, 300, 300));
            window.show();
            stage.set(window);
            var card = new MirrorShotPreview(host, window, image, ignored -> {}, decoded -> {
                copied.complete(decoded.getWidth() > 0);
                return false;
            });
            preview.set(card);
            Button copy = (Button) host.lookup(".shot-action.primary");
            copy.fire();
            assertThat(copy.isDisabled()).isTrue();
            return null;
        });
        Platform.runLater(started);
        started.get(15, TimeUnit.SECONDS);
        try {
            assertThat(copied.get(15, TimeUnit.SECONDS)).isTrue();
        } finally {
            var finish = new FutureTask<Void>(() -> {
                preview.get().dispose();
                stage.get().hide();
                return null;
            });
            Platform.runLater(finish);
            finish.get(15, TimeUnit.SECONDS);
        }
    }

    private static void review(StackPane host, String name) throws Exception {
        String dir = System.getProperty("screenmoor.review.dir");
        if (dir == null) return;
        String demo = System.getProperty("screenmoor.demo.image");
        if (demo != null && host.lookup("#demo") == null) {
            ImageView view = new ImageView(new Image(Path.of(demo).toUri().toString()));
            view.setId("demo");
            view.setFitWidth(180);
            view.setPreserveRatio(true);
            view.setMouseTransparent(true);
            host.getChildren().addFirst(view);
        }
        host.setStyle("-fx-background-color: #20232b;");
        host.applyCss(); host.layout();
        WritableImage captured = host.snapshot(new SnapshotParameters(), null);
        BufferedImage pixels = new BufferedImage((int) captured.getWidth(),
                (int) captured.getHeight(), BufferedImage.TYPE_INT_ARGB);
        for (int y = 0; y < pixels.getHeight(); y++)
            for (int x = 0; x < pixels.getWidth(); x++)
                pixels.setRGB(x, y, captured.getPixelReader().getArgb(x, y));
        Path target = Path.of(dir, name);
        Files.createDirectories(target.getParent());
        javax.imageio.ImageIO.write(pixels, "png", target.toFile());
    }
}
