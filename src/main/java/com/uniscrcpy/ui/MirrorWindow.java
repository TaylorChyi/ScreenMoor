// Modified by ScreenMoor to release the lock cover only on a fresh presented frame.
package com.uniscrcpy.ui;

import com.uniscrcpy.adapter.DeviceAdapter;
import com.uniscrcpy.core.control.InputForwarder;
import com.uniscrcpy.device.DeviceInfo;
import com.uniscrcpy.util.I18n;
import com.uniscrcpy.core.session.MirrorSession;
import com.uniscrcpy.core.session.SessionManager;
import com.uniscrcpy.adapter.VideoConfig;
import javafx.beans.property.SimpleBooleanProperty;
import javafx.css.PseudoClass;
import javafx.geometry.Insets;
import javafx.geometry.Pos;
import javafx.scene.Scene;
import javafx.scene.control.Alert;
import javafx.scene.control.Button;
import javafx.scene.control.Label;
import javafx.scene.control.TextArea;
import javafx.scene.effect.DropShadow;
import javafx.scene.image.ImageView;
import javafx.scene.input.InputMethodEvent;
import javafx.scene.input.KeyCode;
import javafx.scene.input.KeyEvent;
import javafx.scene.layout.Background;
import javafx.scene.layout.BackgroundFill;
import javafx.scene.layout.CornerRadii;
import javafx.scene.layout.HBox;
import javafx.scene.layout.Priority;
import javafx.scene.layout.Region;
import javafx.scene.layout.StackPane;
import javafx.scene.layout.VBox;
import javafx.scene.paint.Color;
import javafx.scene.shape.Rectangle;
import javafx.stage.Stage;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import static com.uniscrcpy.util.I18n.t;

/**
 * 投屏窗口：深色背景 + 圆角阴影画面（居中）+ 右侧悬浮竖排工具条 + 底部细状态栏。
 * 样式对标 DevEco Testing 远控面板；快捷键见 README（⌘ 在 Windows/Linux 为 Ctrl）。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class MirrorWindow {

    private static final Logger log = LoggerFactory.getLogger(MirrorWindow.class);

    private static final Color BG = Color.web("#1b1b1f");
    private static final Color STATUS_BG = Color.web("#FFFFFF");
    private static final Color STATUS_FG = Color.web("#515154");
    private static final double SCREEN_RADIUS = 32;

    private final Stage stage = new Stage();
    private final Label statusBar = new Label(t("mw.init"));
    /** 最近一次「键控」状态栏消息（切语言立即重译；会话原始消息无键，保持原样）。 */
    private String lastStatusKey;
    private Object[] lastStatusArgs = new Object[0];
    private java.util.function.Consumer<I18n.Lang> langListener;
    private volatile MirrorSession session;
    private InputForwarder forwarder;
    private volatile java.util.function.BiConsumer<java.util.List<java.nio.file.Path>, Boolean> fileDropHandler;
    private MirrorFileDrop fileDrop;
    private MirrorWindowPlacement placement;
    private final MirrorWindowMotion windowMotion = new MirrorWindowMotion(stage);
    private boolean miniMode;
    private boolean pinnedBeforeMini;
    private MirrorShotPreview shotPreview;
    private Stage textDialog;
    private MirrorTransferConflict transferConflict;
    private MirrorMiniOverlay miniOverlay;
    private double miniDragX;
    private double miniDragY;
    private boolean miniDragging;
    private boolean miniMoved;

    public void setFileDropHandler(
            java.util.function.BiConsumer<java.util.List<java.nio.file.Path>, Boolean> handler) {
        fileDropHandler = handler;
    }

    public void transferFeedback(String text) {
        Runnable update = () -> {
            if (windowClosed || text == null || text.isBlank()) return;
            if (mirror != null) mirror.feedback("mw.transfer", text);
            else statusBar.setText(text);
        };
        if (javafx.application.Platform.isFxApplicationThread()) update.run();
        else javafx.application.Platform.runLater(update);
    }

    public void showTransferConflict(long token, String name, boolean multiple,
                                     java.util.function.BiConsumer<String, Boolean> reply) {
        Runnable update = () -> {
            if (windowClosed || mirror == null || reply == null) return;
            if (transferConflict == null) transferConflict = new MirrorTransferConflict(mirror.display, this::transferFeedback);
            transferConflict.show(token, name, multiple, reply);
        };
        if (javafx.application.Platform.isFxApplicationThread()) update.run();
        else javafx.application.Platform.runLater(update);
    }

    public void clearTransferConflict(long token) {
        Runnable update = () -> {
            if (transferConflict != null) transferConflict.clear(token);
        };
        if (javafx.application.Platform.isFxApplicationThread()) update.run();
        else javafx.application.Platform.runLater(update);
    }
    private boolean unlockPending;
    private com.uniscrcpy.core.control.LocalZoom localZoom;
    // ScreenMoor waits for actual stream shutdown before allowing reconnect or application exit.
    private final java.util.concurrent.CompletableFuture<Void> stopped = new java.util.concurrent.CompletableFuture<>();
    private Thread starter;

    public java.util.concurrent.CompletionStage<Void> stopped() { return stopped.minimalCompletionStage(); }
    private volatile boolean windowClosed;
    private DeviceInfo device;
    private boolean alwaysOnTop;
    private Runnable onClosed;
    /** 会话注册表（App 注入；M2 多平台/多开锚点）。可空便于离屏测试。 */
    private SessionManager sessions;
    /** 平台适配器（App 按 device.platform 路由注入）。 */
    private DeviceAdapter adapter;
    /** 零画面判定/首帧确认回调（App 注册 → 控制中心卡片实时更新）。 */
    private volatile Runnable noVideoSink;
    private Runnable startupFailure;

    public void setOnStartupFailure(Runnable action) { startupFailure = action; }

    private void startupFailed(RuntimeException error) {
        javafx.application.Platform.runLater(() -> {
            if (windowClosed) return;
            status("mw.startFail", error.getMessage());
            if (startupFailure != null) startupFailure.run();
        });
    }
    private volatile Runnable videoOkSink;
    /** 会话槽位（""=首会话；Android 多开 "#2"/"#3"…）。 */
    private String slot = "";
    // 旋转窗口尺寸锚点：以打开时的窗口为竖屏基准，旋转时做绝对交换（非增量），
    // 杜绝「增量 delta + 最小尺寸钳制」造成的宽度单调漂移（真机 bug：连点旋转越拉越宽）
    private double rotateAnchorW;
    private double rotateAnchorH;
    private boolean windowLandscape;

    public void open(DeviceInfo device, VideoConfig config, boolean controlEnabled,
                     SessionManager sessions, DeviceAdapter adapter) {
        open(device, config, controlEnabled, sessions, adapter, "");
    }

    public void open(DeviceInfo device, VideoConfig config, boolean controlEnabled,
                     SessionManager sessions, DeviceAdapter adapter, String sessionSlot) {
        this.device = device;
        this.sessions = sessions;
        this.adapter = adapter;
        this.slot = sessionSlot == null ? "" : sessionSlot;
        // 渲染器预建：窗口立即上屏（状态栏显示连接进度），会话在后台异步建立。
        // 会话构造含 hdc 调用、startCaptureScreen 设备握手最长 5s+，放 FX 线程会
        // 把主窗口一起冻结（v1.0.3 修复「双击后 10 秒黑屏」的观感问题）
        com.uniscrcpy.core.render.FrameRenderer renderer = new com.uniscrcpy.core.render.FrameRenderer();
        ImageView view = renderer.getView();
        view.setPreserveRatio(true);
        Scene scene;
        if (Boolean.getBoolean("puralink.local")) {
            var actions = buildActions();
            var entries = SideToolbar.menuEntries(actions, capsFor(device));
            mirror = new ScreenMoorMirror(view, actions, entries, dark);
            renderer.onFramePresented(() -> {
                if (windowClosed) return;
                mirror.framePresented();
                if (unlockPending) {
                    unlockPending = false;
                    mirror.setScreenLocked(false);
                }
            });
            mirror.setMiniAction(this::toggleMini);
            miniOverlay = new MirrorMiniOverlay(mirror.display, this::leaveMini);
            content = mirror.display;
            scene = mirror.floatingScene(stage, 412, 710);
            registerAccelerators(scene, entries);
            stage.setTitle(device.model() + "  ·  ScreenMoor");
            stage.setMinWidth(278);
            stage.setMinHeight(250);
        } else {
            scene = classicScene(view);
            registerAccelerators(scene, toolbar.menuEntries());
            stage.setTitle("uniscrcpy — " + device.displayName() + " [" + linkType(device) + "]");
            stage.setMinWidth(360);
            stage.setMinHeight(560);
        }
        stage.setScene(scene);
        scene.getAccelerators().put(new javafx.scene.input.KeyCodeCombination(
                javafx.scene.input.KeyCode.M, javafx.scene.input.KeyCombination.SHORTCUT_DOWN,
                javafx.scene.input.KeyCombination.SHIFT_DOWN), this::toggleMini);
        scene.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_CLICKED, e -> {
            if (miniMode && !resolvingTransfer() && !MirrorShotPreview.contains(e.getTarget())) {
                if (e.getClickCount() >= 2) leaveMini();
                if (e.getTarget() == view) e.consume();
            }
        });
        scene.addEventFilter(javafx.scene.input.MouseEvent.ANY, e -> {
            if (!miniMode || e.getTarget() != view ||
                    e.getEventType() == javafx.scene.input.MouseEvent.MOUSE_CLICKED) return;
            if (e.getEventType() == javafx.scene.input.MouseEvent.MOUSE_PRESSED &&
                    e.getButton() == javafx.scene.input.MouseButton.PRIMARY) {
                miniDragX = e.getScreenX() - stage.getX();
                miniDragY = e.getScreenY() - stage.getY();
                miniDragging = true;
                miniMoved = false;
            } else if (e.getEventType() == javafx.scene.input.MouseEvent.MOUSE_DRAGGED && miniDragging) {
                double x = e.getScreenX() - miniDragX;
                double y = e.getScreenY() - miniDragY;
                // Keep the window under the pointer between the two clicks used to restore it.
                if (miniMoved || Math.hypot(x - stage.getX(), y - stage.getY()) >= 4) {
                    miniMoved = true;
                    stage.setX(x);
                    stage.setY(y);
                    clampIntoVisualBounds(stage);
                }
            } else if (e.getEventType() == javafx.scene.input.MouseEvent.MOUSE_RELEASED && miniDragging) {
                miniDragging = false;
                if (miniMoved) MirrorMiniOverlay.snapToEdge(stage);
            }
            e.consume();
        });
        fileDrop = new MirrorFileDrop(stage, scene, mirror == null ? null : mirror.display,
                () -> fileDropHandler, this::transferFeedback);
        // onCloseRequest 仅拦截标题栏 ✕；工具条关闭走 stage.close() 不触发它。
        // 清理统一挂 setOnHidden（所有关闭路径必经），否则留下僵尸会话无限重连，
        // 与活跃会话互踢设备侧 scrcpy 单例（2026-09-27 卡顿风暴根因）
        stage.setOnCloseRequest(e -> closeSession());
        stage.setOnHidden(e -> closeSession());
        stage.focusedProperty().addListener((o, old, focused) -> {
            if (!focused) windowMotion.finishNow();
        });
        // 语言跟随控制中心：只刷状态栏/工具条文字层，不触碰视频管线（零花屏风险）
        langListener = lang -> {
            if (mirror != null && !windowClosed) {
                mirror.refreshLanguage();
                return;
            }
            if (lastStatusKey != null && !windowClosed) {
                statusBar.setText(t(lastStatusKey, lastStatusArgs));
            }
        };
        I18n.addListener(langListener);
        status("mw.init");
        stage.show();
        if (mirror != null) placement = new MirrorWindowPlacement(stage, mirror);
        if (mirror != null && System.getProperty("jpackage.app-path") != null) {
            var library = java.nio.file.Path.of(System.getProperty("jpackage.app-path"))
                    .resolveSibling("../Frameworks/libMirrorDock.dylib").normalize();
            System.load(library.toString());
            setDockVisible(true);
            dockVisible = true;
            mirror.bindTitleBar(MirrorWindow::setTitleBarVisible, new javafx.scene.robot.Robot()::getMousePosition);
        }
        // Windows 高 DPI 缩放（125%/150%）：JavaFX 逻辑屏高变小（1080p@150% 仅 720），
        // 初始 920 逻辑高的窗口被系统默认定位顶出屏幕外、标题栏不可见（真机反馈
        // 2026-12-07）——show 后立即钳回所在屏幕可视区
        clampIntoVisualBounds(stage);
        rotateAnchorW = stage.getWidth();
        rotateAnchorH = stage.getHeight();
        windowLandscape = false;
        iosFirstFitDone = false;

        starter = new Thread(
                () -> startSession(device, config, controlEnabled, renderer, view, scene),
                "mirror-start-" + device.serial());
        starter.setDaemon(true);
        starter.start();
    }

    private static native void setDockVisible(boolean visible);
    private static native void setTitleBarVisible(boolean visible);
    private boolean dockVisible;
    private ScreenMoorMirror mirror;
    private boolean dark;

    public void setDark(boolean value) {
        dark = value;
        if (mirror != null) mirror.setDark(value);
        if (textDialog != null) {
            textDialog.getScene().getRoot().pseudoClassStateChanged(PseudoClass.getPseudoClass("dark"), value);
        }
    }

    private Scene classicScene(ImageView view) {
        // 圆角裁剪 + 投影，营造设备悬浮感
        Rectangle clip = new Rectangle();
        clip.setArcWidth(SCREEN_RADIUS);
        clip.setArcHeight(SCREEN_RADIUS);
        clip.widthProperty().bind(view.layoutBoundsProperty()
                .map(b -> b.getWidth()));
        clip.heightProperty().bind(view.layoutBoundsProperty()
                .map(b -> b.getHeight()));
        view.setClip(clip);
        DropShadow shadow = new DropShadow();
        shadow.setRadius(18);
        shadow.setOffsetY(6);
        shadow.setColor(Color.rgb(0, 0, 0, 0.55));
        view.setEffect(shadow);

        StackPane screenHolder = new StackPane(view);
        // 画面与窗口边缘：底部间距最大（用户反馈画面贴底），顶部次之、不可缩小
        Insets picPad = new Insets(20, 12, 28, 12);
        screenHolder.setPadding(picPad);
        // 关键：钉死 min/pref，切断「ImageView 当前大小 → 父级 pref → 更多空间分配」
        // 正反馈，否则窗口逐帧无限放大（实测每脉冲 +512px）
        screenHolder.setMinSize(0, 0);
        screenHolder.setPrefSize(0, 0);
        // fit 必须扣除 padding：绑全宽时画面适配盒比可视区大（左右 24/上下 48），
        // 溢出部分被容器裁切——「画面贴边无间距/边角被切」的根因（基线自带，边距
        // 加大后显眼）。clip 圆角同步按可视区。
        view.fitWidthProperty().bind(screenHolder.widthProperty()
                .subtract(picPad.getLeft() + picPad.getRight()));
        view.fitHeightProperty().bind(screenHolder.heightProperty()
                .subtract(picPad.getTop() + picPad.getBottom()));
        // 一次性诊断（画面显示审计 2026-12-01）：首帧后打印 fit 盒与实际显示尺寸，
        // 判定 preserveRatio contain 是否生效（显示宽应=min(fitW, fitH×帧比)）
        view.boundsInParentProperty().addListener((obs, o, b) -> {
            if (b.getWidth() > 10 && !windowClosed) {
                String img = view.getImage() == null ? "none"
                        : view.getImage().getWidth() + "x" + view.getImage().getHeight();
                log.info("picture audit: fitBox={}x{} bounds={}x{} image={} preserveRatio={}",
                        Math.round(view.getFitWidth()), Math.round(view.getFitHeight()),
                        Math.round(b.getWidth()), Math.round(b.getHeight()),
                        img, view.isPreserveRatio());
            }
        });

        // 工具条按设备能力矩阵裁剪（会话异步建立前就要定 UI：不可用的功能不出现）
        this.toolbar = new SideToolbar(buildActions(), capsFor(device));
        SideToolbar toolbar = this.toolbar;
        StackPane toolbarHolder = new StackPane(toolbar);
        toolbarHolder.setPadding(new Insets(2, 18, 2, 0));
        toolbarHolder.setMinSize(0, 0);
        toolbarHolder.setMaxWidth(64);

        // 画面卡片与工具条卡片之间留出间隙：两个独立悬浮框的观感
        HBox content = new HBox(screenHolder, toolbarHolder);
        this.content = content;
        content.setAlignment(Pos.CENTER);
        content.setSpacing(18);
        HBox.setHgrow(screenHolder, Priority.ALWAYS);
        content.setBackground(new Background(new BackgroundFill(BG, CornerRadii.EMPTY, Insets.EMPTY)));

        statusBar.setTextFill(STATUS_FG);
        statusBar.setPadding(new Insets(6, 12, 8, 12));
        // 中文渲染行高偏高：显式固定高度防缩放后文字下缘被裁（用户实测截图 2026-12-01）
        statusBar.setMinHeight(32);
        statusBar.setPrefHeight(32);
        // VBox 根：画面区 Vgrow ALWAYS 伸缩，状态栏固定 pref 高度永不裁切
        // （BorderPane 结构下窗口高度紧张时状态栏会被内容挤压裁切，白底后显眼）
        VBox root = new VBox(content, statusBar);
        VBox.setVgrow(content, Priority.ALWAYS);
        // 状态栏拉满整行（VBox 子节点默认拉宽；右缘对齐由 HBox 行为兜底）
        root.setBackground(new Background(new BackgroundFill(BG, CornerRadii.EMPTY, Insets.EMPTY)));
        statusBar.setMaxWidth(Double.MAX_VALUE);
        statusBar.setMaxHeight(Double.MAX_VALUE);
        statusBar.setAlignment(javafx.geometry.Pos.CENTER_LEFT);
        statusBar.setBackground(new Background(new BackgroundFill(STATUS_BG, CornerRadii.EMPTY, Insets.EMPTY)));

        Scene scene = new Scene(root, 520, 920);
        scene.getStylesheets().add(getClass().getResource("/css/unified-theme.css").toExternalForm());
        scene.getStylesheets().add(toolbarStylesheetUrl());
        stage.getIcons().add(new javafx.scene.image.Image(
                getClass().getResourceAsStream("/icon.png")));
        return scene;
    }

    /** 状态栏键控消息统一入口（FX 线程调用）：记录 key+args，切语言立即重译。 */
    private void status(String key, Object... args) {
        lastStatusKey = key;
        lastStatusArgs = args;
        if (mirror != null) mirror.feedback(key, t(key, args));
        else statusBar.setText(t(key, args));
    }

    /** 后台线程：构造会话（hdc/桥初始化）→ 启动流 → 回 FX 线程挂载输入转发。 */
    private void startSession(DeviceInfo device, VideoConfig config, boolean controlEnabled,
                              com.uniscrcpy.core.render.FrameRenderer renderer, ImageView view, Scene scene) {
        // iOS 多设备（2026-12-07，实例架构）：IosConnection 按 UDID 路由到独立 daemon
        // 实例（IpcInstances.endpointFor/forDevice），会话互不干扰，无需在窗口层
        // select/关会话——钉住与释放由 IpcInstances 的 claim 管理内部处理
        MirrorSession s;
        try {
            s = new MirrorSession(adapter.open(device.serial(), config),
                    msg -> javafx.application.Platform.runLater(() -> {
                        lastStatusKey = null; // 会话原始消息（core 层）无键可重译
                        if (windowClosed) return;
                        if (mirror != null) mirror.sessionMessage(msg);
                        else statusBar.setText(msg);
                    }),
                    renderer);
        } catch (RuntimeException e) {
            log.error("session init failed", e);
            startupFailed(e);
            return;
        }
        if (windowClosed) {
            s.close();
            return;
        }
        session = s;
        // 实测结论事件化上报（无画面/首帧确认），控制中心据此维护卡片标签
        s.onNoVideoOutput(() -> {
            Runnable r = noVideoSink;
            if (r != null) {
                javafx.application.Platform.runLater(r);
            }
        });
        s.onVideoVerified(() -> {
            if (mirror != null) javafx.application.Platform.runLater(() -> {
                if (!windowClosed) mirror.videoReady();
            });
            Runnable r = videoOkSink;
            if (r != null) {
                javafx.application.Platform.runLater(r);
            }
        });
        // 几何驱动（帧比例变化去重回调）：videoRatio 更新 + 首次窗口贴合 + 旋转/转向
        // 时窗口跟随（几何方向与窗口方向不一致才交换——设备方向锁定未转时几何不变，
        // 窗口/映射都不动，点击不受影响）；折叠屏同向比例突变（展开/收起）超阈值重贴合
        s.onVideoGeometry(g -> {
            videoRatio = (double) g[0] / g[1];
            if (windowClosed) {
                return;
            }
            // Android 渲染视口（2026-12-15 OPPO PKB110 黑边定案）：编码器把帧尺寸
            // 对齐到 8 的倍数（1080x2374 → 488x1080），比例差 0.7% → 设备端居中适配
            // 把 ~7px 黑条编进帧内（桌面取证：帧顶 3 行 #000002、帧底 4 行 #010100，
            // 与投屏窗所见黑边一致；server 无 video_size 参数可精确指定，官方 dex
            // 核实）。视口只渲染内容矩形 → 画面纯净；贴合改用内容比例（=屏幕比例），
            // 渲染尺寸与视频内容全链路一致。
            int[] scr = s.deviceScreenSize();
            if (s.platform() == com.uniscrcpy.adapter.Platform.ANDROID
                    && scr != null && scr[0] > 0 && scr[1] > 0) {
                double sw = scr[0];
                double sh = scr[1];
                if ((g[0] > g[1]) != (scr[0] > scr[1])) {
                    double t = sw;
                    sw = sh;
                    sh = t;
                }
                double cs = Math.min(g[0] / sw, g[1] / sh);
                double cw = Math.max(sw * cs, 1);
                double ch = Math.max(sh * cs, 1);
                // 通用性保险（兼容任意设备）：黑条只可能是编码对齐产物（≤1% 量级）；
                // 若裁切超 3%，说明屏幕尺寸假设不可靠（如 wm size 探测失败回退假值、
                // 副屏异尺寸）→ 放弃视口整帧渲染（=旧行为），绝不错切真实内容。
                boolean trustworthy = cw >= g[0] * 0.97 && ch >= g[1] * 0.97;
                javafx.geometry.Rectangle2D vp = new javafx.geometry.Rectangle2D(
                        (g[0] - cw) / 2, (g[1] - ch) / 2, cw, ch);
                double contentRatio = cw / ch;
                javafx.application.Platform.runLater(() -> {
                    if (windowClosed) {
                        return;
                    }
                    view.setViewport(trustworthy ? vp : null);
                });
                if (trustworthy) {
                    videoRatio = contentRatio;
                }
            }
            boolean frameLandscape = frameLandscape(videoRatio, windowFitApplied, windowLandscape);
            boolean needFit = needsWindowFit(windowFitApplied, windowLandscape,
                    frameLandscape, lastFitRatio, videoRatio);
            if (needFit) {
                boolean geometryChanged = windowFitApplied;
                windowLandscape = frameLandscape;
                windowFitApplied = true;
                lastFitRatio = videoRatio;
                javafx.application.Platform.runLater(() -> {
                    if (windowClosed) return;
                    windowMotion.finishNow();
                    var before = MirrorWindowMotion.Bounds.of(stage);
                    boolean wasMini = miniMode;
                    if (wasMini) leaveMiniImmediately();
                    if (geometryChanged && placement != null) placement.save();
                    if (geometryChanged && placement != null) placement.suspend(true);
                    if (geometryChanged && localZoom != null) localZoom.reset();
                    fitWindowToRatio();
                    if (placement != null) placement.orientation(frameLandscape);
                    if (wasMini) enterMiniImmediately();
                    var after = MirrorWindowMotion.Bounds.of(stage);
                    if (geometryChanged) windowMotion.animate(before, after, () -> {
                        if (!miniMode && placement != null) placement.suspend(false);
                    });
                    else if (!miniMode && placement != null) placement.suspend(false);
                });
            }
        });
        try {
            s.start();
        } catch (RuntimeException e) {
            log.error("session start failed", e);
            session = null;
            s.close();
            startupFailed(e);
            return;
        }
        if (windowClosed) {
            // 启动期间窗口已关：立刻回收会话，防僵尸互踢
            s.close();
            return;
        }
        if (sessions != null) {
            sessions.register(s, slot);
        }
        javafx.application.Platform.runLater(() -> attachControl(s, view, scene, controlEnabled));
    }

    /** FX 线程：会话就绪后挂载触摸/键盘/IME 输入转发。 */
    private void attachControl(MirrorSession s, ImageView view, Scene scene, boolean controlEnabled) {
        if (windowClosed || session != s) {
            return;
        }
        if (controlEnabled) {
            // 挂在 ImageView 上：事件坐标即画面坐标，映射无 padding/居中偏移
            forwarder = new InputForwarder(s.controller(), s.mapper(),
                    () -> view.getLayoutBounds().getWidth(),
                    () -> view.getLayoutBounds().getHeight(),
                    s.controlExecutor(),
                    s::videoGeometry);   // 点击前方向自愈（旋转后渲染停顿期 mapper 停旧值）
            // Android 帧空间注入：基准自愈同步开启（折叠屏展开/收起后 mapper 基准跟随帧尺寸）
            forwarder.setGeometryIsBasis(s.mapperFollowsFrame());
            if (s.platform() == com.uniscrcpy.adapter.Platform.HARMONY) {
                forwarder.setPhysicalBasis(s::inputScreenSize);
            }
            forwarder.attach(view);
            localZoom = new com.uniscrcpy.core.control.LocalZoom(view, scene,
                    () -> status("mw.localZoom", Math.round(localZoom.scale() * 100)),
                    () -> forwarder.cancelScroll());
            forwarder.setScrollGuard(() -> localZoom != null && localZoom.isZooming());
            installLongPressFeedback(view);
            stage.focusedProperty().addListener((obs, before, focused) -> {
                if (!focused) forwarder.cancelScroll();
            });
            // 触摸点即输入焦点锚点：键盘打字 / ⌘V 粘贴注入到该位置
            forwarder.setTouchListener(s.textInjector()::setAnchor);
            forwarder.setActivityHook(s::noteInputActivity);
            // 键盘输入：可打印字符攒批注入，控制键走 uinput
            com.uniscrcpy.core.control.KeyInputForwarder keyForwarder =
                    new com.uniscrcpy.core.control.KeyInputForwarder(s.controller(),
                            s.textInjector(), s.controlExecutor());
            keyForwarder.setActivityHook(s::noteInputActivity);
            keyForwarder.setFailureHook(() -> javafx.application.Platform.runLater(() -> {
                if (!windowClosed && session == s) status("mw.textFailed");
            }));
            keyForwarder.attach(scene, () -> !resolvingTransfer());
            s.textInjector().setTypingResultListener(ok -> {
                if (!ok) javafx.application.Platform.runLater(() -> {
                    if (!windowClosed && session == s) status("mw.textFailed");
                });
            });
            // 设备复制 → 宿主剪贴板（scrcpy TYPE_CLIPBOARD 设备消息推送）
            s.onDeviceClipboard(this::onDeviceClipboard);
            // IME（中文输入法）需要焦点节点实现 InputMethodRequests 才会向场景提交事件
            view.setFocusTraversable(true);
            view.setInputMethodRequests(new javafx.scene.input.InputMethodRequests() {
                public javafx.geometry.Point2D getTextLocation(int offset) {
                    return new javafx.geometry.Point2D(0, 0);
                }
                public int getLocationOffset(int x, int y) {
                    return 0;
                }
                public void cancelLatestCommittedText() {
                }
                public String getSelectedText() {
                    return null;
                }
            });
            // IME 需要焦点：必须用事件过滤器，不能用 setOnMousePressed（会覆盖 InputForwarder 的按下处理器，
            // 导致触摸注入与输入锚点全部失效——v1.0.2 回归）
            view.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_PRESSED, e -> view.requestFocus());
            // 诊断：scene 级过滤器观察事件实际到达的目标节点
            scene.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_PRESSED, e ->
                    log.debug("scene press target={} at ({},{})",
                            e.getTarget().getClass().getSimpleName(), e.getSceneX(), e.getSceneY()));
            log.debug("InputForwarder attached to view");
        } else {
            log.warn("mirror window opened WITHOUT control (InputForwarder not attached)");
        }
    }

    private volatile boolean screenOff;
    private SideToolbar toolbar;

    private void installLongPressFeedback(ImageView view) {
        if (!(view.getParent() instanceof StackPane layer)) return;
        var ring = new javafx.scene.shape.Circle(17);
        ring.setManaged(false);
        ring.setMouseTransparent(true);
        ring.setFill(Color.TRANSPARENT);
        ring.setStroke(Color.web("#4dd2aa"));
        ring.setStrokeWidth(2);
        ring.setVisible(false);
        layer.getChildren().add(ring);
        var delay = new javafx.animation.PauseTransition(javafx.util.Duration.millis(450));
        final double[] start = new double[2];
        delay.setOnFinished(e -> {
            if (windowClosed) return;
            ring.setVisible(true);
            status("mw.longPress");
        });
        view.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_PRESSED, e -> {
            if (e.getButton() != javafx.scene.input.MouseButton.PRIMARY || e.isAltDown() || e.isShiftDown()) return;
            var point = view.localToParent(e.getX(), e.getY());
            ring.setCenterX(point.getX());
            ring.setCenterY(point.getY());
            start[0] = e.getSceneX();
            start[1] = e.getSceneY();
            ring.setVisible(false);
            delay.playFromStart();
        });
        view.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_DRAGGED, e -> {
            if (Math.hypot(e.getSceneX() - start[0], e.getSceneY() - start[1]) > 9) {
                delay.stop();
                ring.setVisible(false);
            }
        });
        view.addEventFilter(javafx.scene.input.MouseEvent.MOUSE_RELEASED, e -> {
            delay.stop();
            ring.setVisible(false);
        });
        stage.focusedProperty().addListener((o, before, focused) -> {
            if (!focused) {
                delay.stop();
                ring.setVisible(false);
            }
        });
        stage.showingProperty().addListener((o, before, showing) -> {
            if (!showing) {
                delay.stop();
                ring.setVisible(false);
            }
        });
    }

    private SideToolbar.Actions buildActions() {
        return new SideToolbar.Actions(
                stage::close,
                this::onScreenshot,
                this::onRotate,
                this::onToggleScreenOff,
                this::onPower,
                () -> run(() -> session.controller().keyVolumeUp()),
                () -> run(() -> session.controller().keyVolumeDown()),
                this::onBack,
                () -> run(() -> session.controller().keyHome()),
                this::onRecent,
                this::onPaste,
                this::onTextInput,
                this::onToggleTop,
                this::onAbout,
                this::isAlwaysOnTop,
                () -> screenOff);
    }

    /** iOS：lock 键锁屏后 HID 无法再唤醒（平台限制），状态栏明示。 */
    private void onPower() {
        run(() -> session.controller().keyPower());
        if (device.platform() == com.uniscrcpy.adapter.Platform.IOS) {
            status("mw.iosLock");
            com.uniscrcpy.ui.UiLog.info(t("log.mw.iosLockSent", device.serial()));
        }
    }

    /** iOS：左缘返回手势被 iOS 27 HID 系统过滤（实验定论），状态栏明示替代操作。 */
    private void onBack() {
        run(() -> session.controller().keyBack());
        if (device.platform() == com.uniscrcpy.adapter.Platform.IOS) {
            status("mw.swipeBack");
        }
    }

    /** iOS 最近任务：用户定稿点击提示「功能开发中」（HID 底缘手势区过滤，通道开发中）。 */
    private void onRecent() {
        if (device.platform() == com.uniscrcpy.adapter.Platform.IOS) {
            status("mw.recentsWip");
            com.uniscrcpy.ui.UiLog.info(t("log.mw.recentsClick", device.serial()));
            return;
        }
        run(() -> session.controller().keyRecentTasks());
    }

    /** 熄屏投屏 toggle：面板灭、虚拟显示继续出帧，触摸/按键远控照常。 */
    private void onToggleScreenOff() {
        MirrorSession s = session;
        if (s == null) {
            status("mw.connecting");
            return;
        }
        boolean target = !screenOff;
        run(() -> s.controller().setDisplayPower(target));
        screenOff = target;
        status(target ? "mw.screenOffOn" : "mw.screenOn");
        com.uniscrcpy.ui.UiLog.info(t(target ? "log.mw.screenOffOn" : "log.mw.screenOffOff",
                device.serial()));
        if (toolbar != null) toolbar.refreshToggles();
    }

    private boolean isAlwaysOnTop() {
        return alwaysOnTop;
    }

    private static String linkType(DeviceInfo d) {
        return d.serial().matches("\\d+\\.\\d+\\.\\d+\\.\\d+:\\d+") ? "WLAN" : "USB";
    }

    /** 会话建立前按设备平台/SDK 取能力矩阵（与 ControlCenterView.capsFor 同语义）。 */
    private static com.uniscrcpy.adapter.DeviceCaps capsFor(DeviceInfo d) {
        return switch (d.platform()) {
            case ANDROID -> com.uniscrcpy.adapter.DeviceCaps.android(d.sdkInt());
            // iOS 侧边栏固定全功能按钮集（用户定稿 2026-12-01：不随探测动态变化）——
            // 主页/后退/锁屏/音量±/截图/粘贴固定渲染；此前硬编码 iosViewOnly() 导致
            // 侧边栏永远只有截图按钮
            case IOS -> com.uniscrcpy.adapter.DeviceCaps.iosNativeControl();
            default -> com.uniscrcpy.adapter.DeviceCaps.harmony();
        };
    }

    private boolean resolvingTransfer() {
        return transferConflict != null && transferConflict.isShowing();
    }

    private void registerAccelerators(Scene scene, java.util.List<SideToolbar.MenuEntry> entries) {
        for (var entry : entries) {
            if (entry.shortcut() != null) {
                scene.getAccelerators().put(entry.shortcut(), () -> {
                    if (!resolvingTransfer()) entry.action().run();
                });
            }
        }
    }

    private void run(Runnable action) {
        if (session != null) {
            session.controlExecutor().execute(action);
        }
    }

    // A new request supersedes the previous timeout. Only real frame geometry confirms rotation.
    private final javafx.animation.PauseTransition rotationTimeout =
            new javafx.animation.PauseTransition(javafx.util.Duration.seconds(3));
    private boolean rotateExpectLandscape;
    /** 画面宽高比（w/h，帧几何驱动）：窗口贴合与旋转跟随用。 */
    private volatile double videoRatio = -1;
    /** 首帧后窗口贴合画面比例只做一次（用户自由拖拽不被抢窗口）。 */
    private volatile boolean windowFitApplied;
    /** iOS 首次「设备尺寸 1:1 直通」是否已执行（每窗一次；布局落定后的二次校正不算）。 */
    private volatile boolean iosFirstFitDone;
    /** 最近一次贴合时的画面比例；比例突变（折叠屏展开/收起）超阈值再次贴合。 */
    private volatile double lastFitRatio = -1;
    /**
     * 比例突变重贴合阈值：折叠屏展开/收起是同方向的巨变（如 0.45 → 0.89），
     * 只靠「方向翻转」判据无法覆盖；超过 0.12 视为显示几何切换触发重贴合。
     * 用户手动拖拽引起的比例漂移远小于该值，不会被抢窗口。
     */
    static final double RATIO_REFIT_DELTA = 0.12;
    /** Folding animations can briefly cross 1:1 without changing the usable orientation. */
    static final double SQUARE_ORIENTATION_BAND = 0.08;
    /** 中央内容区（画面+工具条），窗口贴合的 chrome 换算基准。 */
    private javafx.scene.layout.Region content;

    private void onRotate() {
        MirrorSession s = session;
        if (s == null) {
            status("mw.connecting");
            return;
        }
        MirrorSession sessionRef = s;
        // 只发旋转请求——**不乐观切换 mapper、不立即交换窗口**（用户实测 2026-12-02：
        // 设备方向锁定时实际未旋转，乐观切换导致点击全错）。
        // mapper 方向由帧驱动（frameHook+点击自愈）；窗口跟随由 onVideoGeometry
        // （帧几何与窗口方向不一致时才交换——设备真转了窗口才跟随）。
        rotateExpectLandscape = !windowLandscape;
        boolean target = sessionRef.mapper().isHorizontal();
        run(() -> {
            if (target) {
                sessionRef.controller().setRotationVertical();
            } else {
                sessionRef.controller().setRotationHorizontal();
            }
        });
        status("mw.rotateSent");
        rotationTimeout.setOnFinished(e -> {
            if (windowClosed) return;
            if (videoRatio > 0 && rotateExpectLandscape == (videoRatio > 1)) {
                status("mw.rotated");
            } else {
                status("mw.rotateLocked");
                com.uniscrcpy.ui.UiLog.info(t("log.mw.rotateNoEffect", device.serial()));
            }
        });
        rotationTimeout.playFromStart();
    }

    /**
     * 旋转目标窗口尺寸（纯函数便于单测）：竖屏锚点 ↔ 横屏交换，钳到
     * stage 最小尺寸与屏幕可视区之内（屏幕 bounds 由 FX 线程调用方传入，0 表示不钳）。
     */
    static double[] targetSize(boolean landscape, double anchorW, double anchorH,
                               double minW, double minH, double maxW, double maxH) {
        double w = landscape ? anchorH : anchorW;
        double h = landscape ? anchorW : anchorH;
        if (minW > 0) {
            w = Math.max(w, minW);
        }
        if (minH > 0) {
            h = Math.max(h, minH);
        }
        if (maxW > 0) {
            w = Math.min(w, maxW);
        }
        if (maxH > 0) {
            h = Math.min(h, maxH);
        }
        return new double[]{w, h};
    }

    /**
     * 窗口原点钳制（纯函数便于单测）：把窗口左上角 (x, y) 钳进可视区——顶缘/左缘
     * 不越出（标题栏必须可见），右/下缘越出时整体左移/上移；窗口比可视区还大时
     * 钉在可视区左上角。返回 [x, y]。
     *
     * <p>背景（Windows 真机反馈 2026-12-07）：Windows 显示缩放 125%/150% 下
     * JavaFX 用逻辑坐标，逻辑屏高变小（1080p@150% 仅 720 逻辑像素），主窗口 780 /
     * 投屏窗口 920 逻辑高超过屏高，居中/默认定位把 y 算成负值，标题栏恰好整条
     * 顶出屏幕外；macOS 屏幕逻辑尺寸大不触发。</p>
     */
    static double[] clampedOrigin(double x, double y, double w, double h,
                                  double visX, double visY, double visW, double visH) {
        double maxX = Math.max(visX, visX + visW - w);
        double maxY = Math.max(visY, visY + visH - h);
        return new double[]{
                Math.min(Math.max(x, visX), maxX),
                Math.min(Math.max(y, visY), maxY)};
    }

    /**
     * FX 线程：把窗口钳回其所在屏幕的可视区（show 后 / 位置或尺寸变化后调用）。
     * 用窗口实际覆盖的屏幕，不硬编码 primary（多屏/混合 DPI 下 primary 不可靠）；
     * 窗口完全在屏外查不到所属屏幕时退回 primary。
     */
    public static void clampIntoVisualBounds(javafx.stage.Window window) {
        double w = window.getWidth();
        double h = window.getHeight();
        double x = window.getX();
        double y = window.getY();
        if (w <= 0 || h <= 0 || Double.isNaN(x) || Double.isNaN(y)) {
            return;
        }
        var screens = javafx.stage.Screen.getScreensForRectangle(x, y, w, h);
        var vis = (screens.isEmpty() ? javafx.stage.Screen.getPrimary()
                : screens.get(0)).getVisualBounds();
        double[] xy = clampedOrigin(x, y, w, h,
                vis.getMinX(), vis.getMinY(), vis.getWidth(), vis.getHeight());
        if (xy[0] != x) {
            window.setX(xy[0]);
        }
        if (xy[1] != y) {
            window.setY(xy[1]);
        }
    }

    /** 窗口贴合画面比例（几何驱动调用：首次/旋转跟随）：宽取当前与屏幕/比例上限的较小者。 */
    /** 窗口贴合判定（纯函数，可测）：首帧 / 方向翻转 / 同向比例突变（折叠屏展开收起）。 */
    static boolean needsWindowFit(boolean fitApplied, boolean windowLandscape,
                                  boolean frameLandscape, double lastFitRatio, double frameRatio) {
        if (!fitApplied || frameLandscape != windowLandscape) {
            return true;
        }
        return lastFitRatio > 0 && Math.abs(frameRatio - lastFitRatio) > RATIO_REFIT_DELTA;
    }

    static boolean frameLandscape(double ratio, boolean fitApplied, boolean previousLandscape) {
        if (fitApplied && ratio >= 1 - SQUARE_ORIENTATION_BAND
                && ratio <= 1 + SQUARE_ORIENTATION_BAND) return previousLandscape;
        return ratio > 1;
    }

    /**
     * iOS 首次贴合的阶段尺寸（纯函数，可测）：内容区=设备逻辑尺寸（帧=逻辑×2 精确对应），
     * 加 chrome 后钳回可视区——超限时内容区等比缩小保持设备比例；内容区下限防御。
     */
    static double[] iosFirstFitStageSize(double devW, double devH, double chromeW, double chromeH,
                                         double availW, double availH) {
        double cw = Math.max(devW, 120);
        double ch = Math.max(devH, 240);
        double maxCW = Math.max(availW - chromeW, 120);
        double maxCH = Math.max(availH - chromeH, 240);
        double scale = Math.min(1.0, Math.min(maxCW / cw, maxCH / ch));
        cw *= scale;
        ch *= scale;
        return new double[]{cw + chromeW, ch + chromeH};
    }

    private void fitWindowToRatio() {
        double r = videoRatio;
        if (r <= 0 || windowClosed || content == null) {
            return;
        }
        if (rotationTimeout.getStatus() == javafx.animation.Animation.Status.RUNNING
                && rotateExpectLandscape == (r > 1)) {
            rotationTimeout.stop();
            status("mw.rotated");
        }
        if (mirror != null) {
            mirror.fit(stage, r);
            return;
        }
        var screen = javafx.stage.Screen.getPrimary().getVisualBounds();
        double availW = screen.getWidth() - 60;
        double availH = screen.getHeight() - 60;
        double chromeW = stage.getWidth() - content.getWidth();
        double chromeH = stage.getHeight() - content.getHeight();
        boolean land = r > 1;
        // 方向感知最小尺寸：横屏允许矮宽窗口（此前固定 minHeight=560 把横屏钳成竖屏形）
        stage.setMinWidth(land ? 480 : 360);
        stage.setMinHeight(land ? 300 : 560);
        // 长边取当前窗口较大维（旋转时体量守恒），按方向铺到长边
        double longSide = Math.max(stage.getWidth(), stage.getHeight());
        // iOS 首次贴合直通（2026-12-07）：内容区=设备逻辑尺寸 1:1，绕开 longSide→比例
        // 回算（chrome 测量与布局赛跑：实测内容高读到 630（应 798）→ 窗宽 362（应 440），
        // 画面 180px 浪费）。布局落定后二次校正 chrome 收敛。
        var s0 = session;
        if (!iosFirstFitDone && s0 != null
                && s0.platform() == com.uniscrcpy.adapter.Platform.IOS) {
            int[] dev = s0.deviceScreenSize();
            if (dev != null && dev[0] > 0 && dev[1] > 0) {
                iosFirstFitDone = true;
                double devW = land ? Math.max(dev[0], dev[1]) : Math.min(dev[0], dev[1]);
                double devH = land ? Math.min(dev[0], dev[1]) : Math.max(dev[0], dev[1]);
                double cw0 = stage.getWidth() - content.getWidth();
                double ch0 = stage.getHeight() - content.getHeight();
                double[] s1 = iosFirstFitStageSize(devW, devH, cw0, ch0,
                        screen.getWidth() - 60, screen.getHeight() - 60);
                stage.setWidth(s1[0]);
                stage.setHeight(s1[1]);
                rotateAnchorW = s1[0];
                rotateAnchorH = s1[1];
                log.info("ios first fit: device {}x{} -> stage {}x{}", Math.round(devW),
                        Math.round(devH), Math.round(s1[0]), Math.round(s1[1]));
                // 布局落定后校正一次：内容已固定为设备尺寸 → chrome 复测收敛
                javafx.application.Platform.runLater(() -> {
                    if (windowClosed || content == null || session == null) {
                        return;
                    }
                    var scr2 = javafx.stage.Screen.getPrimary().getVisualBounds();
                    double[] s2 = iosFirstFitStageSize(devW, devH,
                            stage.getWidth() - content.getWidth(),
                            stage.getHeight() - content.getHeight(),
                            scr2.getWidth() - 60, scr2.getHeight() - 60);
                    stage.setWidth(s2[0]);
                    stage.setHeight(s2[1]);
                    clampIntoVisualBounds(stage);
                });
                return;
            }
        }
        double w, h;
        // Android 缩放尺寸修正（2026-12-14，OPPO PKB110 黑边定案）：旧式把画面比例套在
        // 「整个内容区」上，但画面卡片比内容区窄一个工具条列(64+18)与左右留白(24)、
        // 矮一个上下留白(48)——卡片比例永远≠画面比例，contain 居中必在卡片内留下上下
        // 黑边。修正：比例约束加在「画面卡片盒」上（盒比例≡画面比例 → 画面恰好铺满
        // 卡片，卡片外观/留白/圆角/投影全部维持原样）。iOS/鸿蒙沿用旧式（禁改区）。
        boolean boxFit = session != null
                && session.platform() == com.uniscrcpy.adapter.Platform.ANDROID;
        double extraW = boxFit ? 64 + 18 + 24 : 0;   // 工具条列+列间距+卡片左右留白
        double extraH = boxFit ? 20 + 28 : 0;        // 卡片上下留白
        if (land) {
            double cw = Math.min(Math.max(longSide, 720), availW) - chromeW - extraW;
            double ch = cw / r + extraH;
            h = ch + extraH + chromeH;
            w = cw + extraW + chromeW;
            if (h > availH) {
                ch = availH - chromeH - extraH;
                cw = ch * r + extraW;
                h = ch + extraH + chromeH;
                w = cw + extraW + chromeW;
            }
        } else {
            double ch = Math.min(Math.max(longSide, 760), availH) - chromeH - extraH;
            double cw = ch * r + extraW;
            w = cw + extraW + chromeW;
            h = ch + extraH + chromeH;
            if (w > availW) {
                cw = availW - chromeW - extraW;
                ch = cw / r + extraH;
                w = cw + extraW + chromeW;
                h = ch + extraH + chromeH;
            }
        }
        w = Math.max(w, stage.getMinWidth());
        h = Math.max(h, stage.getMinHeight());
        stage.setWidth(w);
        stage.setHeight(h);
        // 旋转锚点同步为「比例匹配」尺寸
        rotateAnchorW = w;
        rotateAnchorH = h;
        log.info("window fit to video ratio {}: {}x{} ({})",
                String.format("%.3f", r), Math.round(w), Math.round(h), land ? "landscape" : "portrait");
        // 尺寸变化后窗口原点仍须在可视区内（贴合变大时右/下缘可能越出）
        clampIntoVisualBounds(stage);
    }

    /** 设备剪贴板推送 → 置宿主系统剪贴板（可直接 ⌘V 粘贴）。实现方线程调用，切 FX。 */
    private void onDeviceClipboard(String text) {
        javafx.application.Platform.runLater(() -> {
            if (text == null || text.isEmpty()) {
                return;
            }
            var content = new javafx.scene.input.ClipboardContent();
            content.putString(text);
            javafx.scene.input.Clipboard.getSystemClipboard().setContent(content);
            // 数字以字符串传入：MessageFormat 的 {0} 对 Integer 做千分位分组（1,234）
            status("mw.clipSync", String.valueOf(text.length()));
            com.uniscrcpy.ui.UiLog.info(t("log.mw.clipSync", device.serial(),
                    String.valueOf(text.length())));
        });
    }

    private void onPaste() {
        if (session == null) {
            return;
        }
        var cb = javafx.scene.input.Clipboard.getSystemClipboard();
        String text = cb == null ? null : cb.getString();
        if (text == null || text.isEmpty()) {
            status("mw.clipEmpty");
            return;
        }
        sendText(text, null);
    }

    private void sendText(String text, java.util.function.Consumer<Boolean> completed) {
        MirrorSession target = session;
        if (target == null || text == null || text.isEmpty()) {
            if (completed != null) completed.accept(false);
            return;
        }
        status("mw.textSending");
        target.textInjector().injectNowResult(text).whenComplete((ok, error) ->
                javafx.application.Platform.runLater(() -> {
                    boolean success = !windowClosed && session == target
                            && error == null && Boolean.TRUE.equals(ok);
                    if (windowClosed || session != target) {
                        if (completed != null) completed.accept(false);
                        return;
                    }
                    if (success) {
                        status("mw.textSent", String.valueOf(text.length()));
                    } else {
                        status("mw.textFailed");
                    }
                    if (completed != null) completed.accept(success);
                }));
    }

    static String remainingDraftAfterSend(String current, String sent, boolean success) {
        return success && current.startsWith(sent) ? current.substring(sent.length()) : current;
    }

    private void onTextInput() {
        if (session == null) return;
        if (textDialog != null) {
            textDialog.requestFocus();
            return;
        }
        var dialog = new Stage();
        dialog.initOwner(stage);
        dialog.setTitle("ScreenMoor");
        dialog.setScene(textInputScene(dark, this::sendText));
        dialog.setMinWidth(320);
        dialog.setMinHeight(224);
        dialog.setOnHidden(e -> textDialog = null);
        textDialog = dialog;
        dialog.show();
        dialog.getScene().lookup(".text-area").requestFocus();
    }

    static Scene textInputScene(boolean dark, java.util.function.BiConsumer<String,
            java.util.function.Consumer<Boolean>> submit) {
        var phone = ScreenMoorMirror.glyph("M4 1H13Q16 1 16 4V19Q16 22 13 22H4Q1 22 1 19V4Q1 1 4 1Z "
                + "M7 4H10M7 19H10");
        var title = new Label(t("mw.textTitle"), phone);
        title.getStyleClass().add("compose-title");
        var area = new TextArea();
        area.setPromptText(t("mw.textPrompt"));
        area.setAccessibleText(title.getText());
        area.setWrapText(true);
        area.setMinSize(0, 0);
        VBox.setVgrow(area, Priority.ALWAYS);

        var hint = new Label(t("mw.textHint"));
        hint.getStyleClass().add("hint");
        hint.setWrapText(true);
        hint.setMinWidth(0);
        hint.setMaxWidth(Double.MAX_VALUE);
        HBox.setHgrow(hint, Priority.ALWAYS);
        var sending = new SimpleBooleanProperty();
        var composing = new SimpleBooleanProperty();
        area.addEventFilter(InputMethodEvent.INPUT_METHOD_TEXT_CHANGED,
                event -> composing.set(!event.getComposed().isEmpty()));
        var send = new Button(t("mw.textSend"),
                ScreenMoorMirror.glyph("M1 6L13 1L9 14L6 9ZM6 9L13 1"));
        send.getStyleClass().addAll("compose-send", "primary");
        send.setMinWidth(Region.USE_PREF_SIZE);
        send.disableProperty().bind(sending.or(composing).or(area.lengthProperty().isEqualTo(0)));
        send.setOnAction(e -> {
            if (send.isDisabled()) return;
            String text = area.getText();
            sending.set(true);
            send.setText(t("mw.textSending"));
            submit.accept(text, success -> {
                sending.set(false);
                send.setText(t("mw.textSend"));
                if (success) {
                    String draft = remainingDraftAfterSend(area.getText(), text, true);
                    if (!draft.equals(area.getText())) {
                        area.setText(draft);
                        area.positionCaret(draft.length());
                    }
                }
                if (area.getScene().getWindow() != null && area.getScene().getWindow().isShowing()) {
                    area.requestFocus();
                }
            });
        });
        area.addEventFilter(KeyEvent.KEY_PRESSED, event -> {
            if (event.getCode() != KeyCode.ENTER) return;
            event.consume();
            if (composing.get()) return;
            if (event.isShiftDown()) area.replaceSelection("\n");
            else send.fire();
        });

        var footer = new HBox(12, hint, send);
        footer.setAlignment(Pos.CENTER_LEFT);
        var root = new VBox(13, title, area, footer);
        root.getStyleClass().addAll("mirror", "text-composer");
        root.pseudoClassStateChanged(PseudoClass.getPseudoClass("dark"), dark);
        var scene = new Scene(root, 432, 234);
        scene.getStylesheets().add(ScreenMoorMirror.STYLE);
        return scene;
    }

    private void onToggleTop() {
        if (miniMode) return;
        alwaysOnTop = !alwaysOnTop;
        stage.setAlwaysOnTop(alwaysOnTop);
        if (mirror != null) mirror.refreshPin();
        // 状态栏提示是即时的（会被每秒 FPS 统计覆盖）；持久状态见菜单「窗口置顶」的 ✓ 标记
        status(alwaysOnTop ? "mw.pinned" : "mw.unpinned");
    }

    private void toggleMini() {
        if (mirror == null || windowClosed) return;
        if (miniMode) leaveMini();
        else enterMini();
    }

    private void enterMini() {
        if (miniMode || mirror == null || !windowFitApplied) return;
        windowMotion.stop();
        var before = MirrorWindowMotion.Bounds.of(stage);
        enterMiniImmediately();
        windowMotion.animate(before, MirrorWindowMotion.Bounds.of(stage), null);
    }

    private void enterMiniImmediately() {
        if (miniMode || mirror == null || !windowFitApplied) return;
        if (placement != null) placement.suspend(true);
        pinnedBeforeMini = alwaysOnTop;
        miniMode = true;
        mirror.setMiniMode(true);
        if (miniOverlay != null) miniOverlay.setMini(true);
        stage.setAlwaysOnTop(true);
        stage.setMinWidth(180);
        stage.setMinHeight(160);
        var screens = javafx.stage.Screen.getScreensForRectangle(stage.getX(), stage.getY(),
                stage.getWidth(), stage.getHeight());
        var bounds = (screens.isEmpty() ? javafx.stage.Screen.getPrimary() : screens.getFirst()).getVisualBounds();
        double maxWidth = Math.min(bounds.getWidth() * 0.42, 340);
        double maxHeight = Math.min(bounds.getHeight() * 0.42, 370);
        double[] miniSize = ScreenMoorMirror.videoSize(videoRatio, 370, maxWidth, maxHeight);
        double centerX = stage.getX() + stage.getWidth() / 2;
        double centerY = stage.getY() + stage.getHeight() / 2;
        stage.setWidth(Math.max(180, miniSize[0]));
        stage.setHeight(Math.max(160, miniSize[1]));
        stage.setX(centerX < bounds.getMinX() + bounds.getWidth() / 2
                ? bounds.getMinX() + 12 : bounds.getMaxX() - stage.getWidth() - 12);
        stage.setY(centerY < bounds.getMinY() + bounds.getHeight() / 2
                ? bounds.getMinY() + 12 : bounds.getMaxY() - stage.getHeight() - 12);
        clampIntoVisualBounds(stage);
    }

    private void leaveMini() {
        if (!miniMode) return;
        windowMotion.stop();
        var before = MirrorWindowMotion.Bounds.of(stage);
        leaveMiniImmediately();
        if (placement != null) placement.suspend(true);
        stage.setMinWidth(180);
        stage.setMinHeight(160);
        windowMotion.animate(before, MirrorWindowMotion.Bounds.of(stage), () -> {
            stage.setMinWidth(278);
            stage.setMinHeight(250);
            if (placement != null) placement.suspend(false);
        });
    }

    private void leaveMiniImmediately() {
        if (!miniMode) return;
        miniMode = false;
        miniDragging = false;
        mirror.setMiniMode(false);
        if (miniOverlay != null) miniOverlay.setMini(false);
        stage.setAlwaysOnTop(pinnedBeforeMini);
        stage.setMinWidth(278);
        stage.setMinHeight(250);
        if (placement != null) {
            placement.suspend(false);
            placement.restore();
        }
    }

    private void onScreenshot() {
        MirrorSession current = session;
        if (current == null) {
            return;
        }
        if (mirror != null) status("mw.shotSaving");
        current.controlExecutor().execute(() -> {
            boolean ok;
            String detail;
            try {
                detail = String.valueOf(current.saveScreenshot());
                ok = true;
            } catch (Exception ex) {
                detail = ex.getMessage();
                ok = false;
            }
            boolean finalOk = ok;
            String finalDetail = detail;
            javafx.application.Platform.runLater(() -> {
                if (!windowClosed && session == current) {
                    status(finalOk ? "mw.shotSaved" : "mw.shotFail", finalDetail);
                    if (finalOk && mirror != null && !mirror.isContentCovered()) {
                        if (shotPreview != null) shotPreview.dispose();
                        shotPreview = new MirrorShotPreview(mirror.display, stage,
                                java.nio.file.Path.of(finalDetail), this::transferFeedback);
                    }
                }
            });
        });
    }

    private void onAbout() {
        if (mirror != null) {
            mirror.about();
            return;
        }
        // displayName 已包含序列号，不再重复拼接；内容/样式走共享 AboutDialog
        // （视频源实现细节行已删，2026-12-05 用户定稿）
        String deviceText = device != null ? device.displayName() : t("mw.notConnected");
        AboutDialog.showWithDevice(stage, deviceText);
    }

    /**
     * 工具条样式表的 data: URL；包可见便于离屏快照验证。
     */
    static String toolbarStylesheetUrl() {
        return UiStyles.dataUrl(toolbarCss());
    }

    /** 工具条 + 菜单样式（深色玻璃拟态，与控制中心主题一致）；包可见便于离屏快照验证。 */
    static String toolbarCss() {
        return """
                .tool-pill {
                    -fx-background-color: rgba(24, 28, 36, 0.88);
                    -fx-background-radius: 18;
                    -fx-border-color: rgba(255, 255, 255, 0.10);
                    -fx-border-radius: 18;
                    -fx-padding: 5 7 5 7;
                    -fx-effect: dropshadow(gaussian, rgba(0,0,0,0.55), 16, 0, 0, 4);
                }
                .tool-btn {
                    -fx-background-color: transparent;
                    -fx-background-radius: 9;
                    -fx-cursor: hand;
                    -fx-padding: 6;
                }
                .tool-btn .glyph, .tool-btn Label { -fx-text-fill: #c6cdd9; }
                .tool-btn:hover { -fx-background-color: rgba(91, 140, 255, 0.18); }
                .tool-btn:pressed { -fx-background-color: rgba(91, 140, 255, 0.28); }
                .tool-btn.active { -fx-background-color: rgba(91, 140, 255, 0.30); }
                .tool-sep { -fx-background-color: rgba(255, 255, 255, 0.14); }
                /* Separator 的亮线是内部 .line（Modena 默认白线），必须盖 .line 才生效 */
                .tool-sep .line, .menu-sep .line {
                    -fx-background-color: rgba(255, 255, 255, 0.16);
                    -fx-border-color: transparent;
                    -fx-border-insets: 0;
                    -fx-background-insets: 0;
                }
                .menu-panel {
                    -fx-background-color: #1b202b;
                    -fx-background-radius: 12;
                    -fx-padding: 8;
                    -fx-effect: dropshadow(gaussian, rgba(0,0,0,0.55), 18, 0, 0, 4);
                    -fx-border-color: rgba(255, 255, 255, 0.12);
                    -fx-border-radius: 12;
                }
                .menu-row {
                    -fx-padding: 9 14 9 12;
                    -fx-cursor: hand;
                    -fx-min-width: 230;
                    -fx-background-radius: 8;
                }
                .menu-row:hover { -fx-background-color: rgba(91, 140, 255, 0.14); }
                .menu-label { -fx-text-fill: #e8eaf0; -fx-font-size: 13; }
                .menu-shortcut { -fx-text-fill: #a9b3c4; -fx-font-size: 12; }
                .menu-check { -fx-text-fill: #34d399; -fx-font-size: 13; -fx-font-weight: bold; }
                .menu-sep { -fx-background-color: rgba(255, 255, 255, 0.10); }
                .about-dialog { -fx-background-color: #FFFFFF; }
                .about-dialog .button {
                    -fx-background-color: #5b8cff;
                    -fx-text-fill: #ffffff;
                    -fx-background-radius: 8;
                    -fx-padding: 6 22 6 22;
                    -fx-cursor: hand;
                }
                .about-dialog .button:hover { -fx-background-color: #3e6ee0; }
                .about-dialog .button:pressed { -fx-background-color: #315bbf; }
                .statusbar-label { -fx-text-fill: #9a9aa2; }
                """;
    }

    /**
     * 关窗清理。会话清理（stopCaptureScreen 等 RPC）放到后台线程：会话可能仍在
     * 同步启动中（设备握手最长数秒），FX 线程不能跟着阻塞。onClosed 必须总是
     * 触发——否则 App 的 serial→窗口映射残留，同设备再也无法重开。
     */
    public void closeSession() {
        if (windowClosed) {
            // 重入去重（2026-12-08）：标题栏 ✕ 路径会 onCloseRequest→closeSession→
            // 系统 hide→setOnHidden→closeSession 双触发，清理只认第一次入口
            return;
        }
        windowClosed = true;
        windowMotion.stop();
        var release = forwarder == null ? null : forwarder.cancelScroll();
        if (localZoom != null) localZoom.reset();
        if (fileDrop != null) fileDrop.dispose();
        if (miniOverlay != null) miniOverlay.dispose();
        if (transferConflict != null) transferConflict.dispose();
        if (shotPreview != null) shotPreview.dispose();
        if (placement != null) placement.dispose();
        rotationTimeout.stop();
        if (langListener != null) {
            I18n.removeListener(langListener); // 语言监听随窗口销毁，防跨窗口泄漏
        }
        if (dockVisible) setDockVisible(false);
        if (mirror != null) mirror.dispose();
        SideToolbar tb = toolbar;
        if (tb != null) {
            tb.dispose();
        }
        Thread cleaner = new Thread(() -> {
            try {
                if (starter != null) starter.join();
                MirrorSession s = session;
                session = null;
                if (s != null) {
                    // 卸载设备桥前先抬起手指。设备已断开时不冻结窗口或无限等待。
                    if (release != null) {
                        release.completeOnTimeout(null, 300, java.util.concurrent.TimeUnit.MILLISECONDS).join();
                    }
                    if (sessions != null) sessions.unregister(s.platform(), s.serial(), slot);
                    s.close();
                }
                stopped.complete(null);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                stopped.completeExceptionally(e);
            } catch (RuntimeException e) {
                stopped.completeExceptionally(e);
                log.warn("mirror shutdown failed", e);
            }
        }, "mirror-close");
        cleaner.setDaemon(false);
        cleaner.start();
        if (onClosed != null) {
            onClosed.run();
        }
        // **窗口随之关闭**（bug 修复 2026-12-08：设备卡片「结束投屏会话」/批量「全部断开」
        // 直接调本方法时只清会话没人关窗，留下无会话残窗）。hide 对所有入口幂等安全：
        // 标题栏 ✕ 路径窗口已先由系统关闭（hide no-op）；本路径的 hide 触发 OnHidden
        // 链再入本方法，被上方入口守卫吸收
        javafx.application.Platform.runLater(stage::hide);
    }

    /** 注册会话清理完成回调（App 据此维护 serial→窗口映射）。 */
    public void setOnClosed(Runnable onClosed) {
        this.onClosed = onClosed;
    }

    /** 注册零画面实测回调（App → 控制中心卡片；FX 线程回调）。 */
    public void setContentProtected(boolean blocked) {
        if (blocked && forwarder != null) forwarder.cancelScroll();
        if (blocked && shotPreview != null) { shotPreview.dispose(); shotPreview = null; }
        if (!windowClosed && mirror != null) mirror.setContentProtected(blocked);
    }

    public void setScreenLocked(boolean locked) {
        if (!javafx.application.Platform.isFxApplicationThread()) {
            javafx.application.Platform.runLater(() -> setScreenLocked(locked));
            return;
        }
        if (windowClosed || mirror == null) return;
        if (locked) {
            if (shotPreview != null) { shotPreview.dispose(); shotPreview = null; }
            unlockPending = false;
            if (forwarder != null) forwarder.cancelScroll();
            mirror.setScreenLocked(true);
            return;
        }
        // Privacy and lock transitions share this path on return to an ordinary screen.
        // Never reveal a packet that was already waiting for decode or FX presentation.
        if (session != null) session.requireFreshFrame();
        unlockPending = true;
    }

    public void setOnNoVideoOutput(Runnable sink) {
        this.noVideoSink = sink;
    }

    /** 注册首帧确认回调（App → 控制中心卡片；FX 线程回调）。 */
    public void setOnVideoVerified(Runnable sink) {
        this.videoOkSink = sink;
    }

    /** 已有同设备窗口时置前并聚焦，避免重复开会话互踢。 */
    public void requestFocus() {
        if (stage.isIconified()) {
            stage.setIconified(false);
        }
        stage.toFront();
        stage.requestFocus();
    }
}
