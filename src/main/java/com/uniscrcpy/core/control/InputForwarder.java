package com.uniscrcpy.core.control;

import com.uniscrcpy.adapter.ControlChannel;

import javafx.scene.input.MouseButton;
import javafx.scene.input.MouseEvent;
import javafx.scene.input.ScrollEvent;
import javafx.scene.Node;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.DoubleSupplier;

/**
 * 把 JavaFX 鼠标/滚轮事件转发为设备控制。
 * - 左键 = 触摸（touchDown/Move/Up），右键/中键 = 鼠标事件透传；
 * - 移动节流 ≤60Hz；
 * - 所有事件在 FX 线程触发，uitest 通道是同步 RPC，因此控制调用走单线程执行器串行化。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class InputForwarder {

    private static final Logger log = LoggerFactory.getLogger(InputForwarder.class);

    private static final long MOVE_MIN_INTERVAL_MS = 16;

    private final ControlChannel controller;
    private final CoordinateMapper mapper;
    private final DoubleSupplier viewWidth;
    private final DoubleSupplier viewHeight;
    private final ScheduledExecutorService controlExecutor;
    private final TrackpadGesture trackpad;
    /** 最新帧几何 {w,h}（可空）：点击前自愈校正 mapper 方向——旋转后渲染停顿/静止帧
     *  缺失时 frameHook 不跑，mapper 方向停旧值导致点击全错（用户实测 2026-12-02）。 */
    private final java.util.function.Supplier<int[]> geometrySupplier;

    private java.util.function.Supplier<int[]> physicalBasis;
    private int[] lastPoint;
    private boolean pressing;
    private MouseButton pressingButton;
    private DragFrame drag;

    // Keep just the newest position while the device is busy. Each press owns
    // its frame so a queued task cannot move a subsequent touch.
    private final class DragFrame implements Runnable {
        final MouseButton button;
        final AtomicReference<int[]> latest = new AtomicReference<>();
        long nextFrame;

        DragFrame(MouseButton button) { this.button = button; }

        void offer(int[] point) {
            if (latest.getAndSet(point) != null) return;
            activityHook.run();
            long now = System.nanoTime();
            long wait = Math.max(0, nextFrame - now);
            nextFrame = now + wait + TimeUnit.MILLISECONDS.toNanos(MOVE_MIN_INTERVAL_MS);
            controlExecutor.schedule(this, wait, TimeUnit.NANOSECONDS);
        }

        @Override public void run() {
            int[] p = latest.getAndSet(null);
            if (p == null) return;
            try {
                if (button == MouseButton.PRIMARY) controller.touchMove(p[0], p[1]);
                else controller.mouseMove(buttonName(button), p[0], p[1]);
            } catch (RuntimeException ex) {
                log.warn("drag failed: {}", ex.toString());
            }
        }
    }
    private enum ScrollPhase { IDLE, ACTIVE, CANCELLED }
    private enum ScrollAxis { UNDECIDED, VERTICAL, HORIZONTAL }
    private ScrollPhase scrollPhase = ScrollPhase.IDLE;
    private ScrollAxis scrollAxis = ScrollAxis.UNDECIDED;
    private double scrollX, scrollY;
    private long lastTouchScrollNs;
    /**
     * 基准自愈开关（Android mapperFollowsFrame=true）：开启时最新帧几何同时用于
     * 校正 mapper 尺寸基准（折叠屏展开/收起切换显示分辨率——渲染停顿期 frameHook
     * 不跑，与方向自愈同一窗口期）。iOS/鸿蒙注入用逻辑/物理坐标（≠帧尺寸），保持 false。
     */
    private boolean geometryIsBasis;
    /** 最近一次基准自愈的帧尺寸（去重；0=未自愈过）。 */
    private int lastHealedW;
    private int lastHealedH;

    /** 开启基准自愈（帧尺寸即 mapper 基准，Android 专属；见 geometryIsBasis 注释）。 */
    public void setGeometryIsBasis(boolean geometryIsBasis) {
        this.geometryIsBasis = geometryIsBasis;
    }
    /** 触摸监听（TextInjector 回填输入焦点锚点用）；可空。 */
    private java.util.function.BiConsumer<Integer, Integer> touchListener;
    /** 输入活动钩子（看门狗"输入预言机"：有注入却画面不变 → 流真死）；可空。 */
    private Runnable activityHook = () -> { };
    private java.util.function.BooleanSupplier scrollGuard = () -> false;

    public void setScrollGuard(java.util.function.BooleanSupplier guard) {
        scrollGuard = guard == null ? () -> false : guard;
    }

    /** 注册触摸按下监听（设备坐标），用于键盘/粘贴注入的焦点锚点。 */
    public void setTouchListener(java.util.function.BiConsumer<Integer, Integer> listener) {
        this.touchListener = listener;
    }

    /** 注册输入活动钩子（每次实际下发控制事件时触发）。 */
    public void setActivityHook(Runnable hook) {
        this.activityHook = hook != null ? hook : () -> { };
    }

    public InputForwarder(ControlChannel controller, CoordinateMapper mapper,
                          DoubleSupplier viewWidth, DoubleSupplier viewHeight,
                          ScheduledExecutorService controlExecutor) {
        this(controller, mapper, viewWidth, viewHeight, controlExecutor, null);
    }

    public InputForwarder(ControlChannel controller, CoordinateMapper mapper,
                          DoubleSupplier viewWidth, DoubleSupplier viewHeight,
                          ScheduledExecutorService controlExecutor,
                          java.util.function.Supplier<int[]> geometrySupplier) {
        this.controller = controller;
        this.mapper = mapper;
        this.viewWidth = viewWidth;
        this.viewHeight = viewHeight;
        this.controlExecutor = controlExecutor;
        this.trackpad = new TrackpadGesture(controller, controlExecutor, () -> activityHook.run());
        this.geometrySupplier = geometrySupplier;
    }

    public void attach(Node node) {
        node.setOnMousePressed(this::onPressed);
        node.setOnMouseDragged(this::onDragged);
        node.setOnMouseReleased(this::onReleased);
        node.setOnScrollStarted(e -> {
            if (e.isInertia()) return;
            scrollPhase = ScrollPhase.ACTIVE;
            scrollAxis = ScrollAxis.UNDECIDED;
            scrollX = scrollY = 0;
            trackpad.begin();
            if (e.getDeltaX() != 0 || e.getDeltaY() != 0) onScroll(e);
        });
        node.setOnScrollFinished(e -> finishScroll());
        node.setOnScroll(this::onScroll);
    }

    private void finishScroll() {
        scrollPhase = ScrollPhase.IDLE;
        scrollAxis = ScrollAxis.UNDECIDED;
        scrollX = scrollY = 0;
        lastTouchScrollNs = 0;
        trackpad.finish();
    }

    public CompletableFuture<Void> cancelScroll() {
        if (scrollPhase == ScrollPhase.ACTIVE) scrollPhase = ScrollPhase.CANCELLED;
        scrollAxis = ScrollAxis.UNDECIDED;
        scrollX = scrollY = 0;
        lastTouchScrollNs = 0;
        return trackpad.cancel();
    }

    /** Harmony reports physical pixels asynchronously, even while the last frame stays still. */
    public void setPhysicalBasis(java.util.function.Supplier<int[]> basis) {
        physicalBasis = basis;
    }

    private boolean syncGeometry() {
        // 方向自愈：最新帧几何与 mapper 方向不符时先校正（旋转后渲染停顿期 frameHook
        // 不跑，mapper 停旧方向——点击全错的根因）。帧方向=server 实际状态，可信。
        var g = geometrySupplier == null ? null : geometrySupplier.get();
        if (physicalBasis != null) {
            int[] size = physicalBasis.get();
            if (g == null || size == null || size[0] <= 0 || size[1] <= 0) return false;
            mapper.setBasis(size[0], size[1]);
        }
        if (g != null && g[0] > 0) {
            boolean landscape = g[0] > g[1];
            if (landscape != mapper.isHorizontal()) {
                mapper.setHorizontal(landscape);
            }
            // 基准自愈（Android）：折叠屏/分辨率切换后帧尺寸变了，mapper 基准同步
            // 跟随（与 frameHook refreshGeometryBasis 同语义；此处覆盖渲染停顿窗口期）。
            // 基准归一化竖屏 {min,max}——横屏帧原始尺寸直接入基准会被 setHorizontal
            // 二次互换（旋转后点击全错，MBH-AN10 真机实锤 2026-12-07）
            if (geometryIsBasis && (g[0] != lastHealedW || g[1] != lastHealedH)) {
                mapper.setBasis(Math.min(g[0], g[1]), Math.max(g[0], g[1]));
                lastHealedW = g[0];
                lastHealedH = g[1];
            }
        }
        return true;
    }

    private int[] map(MouseEvent e) {
        return lastPoint = mapper.toDevice(e.getX(), e.getY(), viewWidth.getAsDouble(), viewHeight.getAsDouble());
    }

    private void onPressed(MouseEvent e) {
        cancelScroll();
        if (!syncGeometry()) return;
        pressing = true;
        pressingButton = e.getButton();
        drag = new DragFrame(pressingButton);
        int[] p = map(e);
        if (touchListener != null) {
            touchListener.accept(p[0], p[1]);
        }
        log.debug("mouse {} pressed scene=({},{}) -> device=({},{})",
                e.getButton(), e.getX(), e.getY(), p[0], p[1]);
        // 语义键单发（2026-12-07 三端统一，原 Android scrcpy 通道惯例上收共享层）：
        // 右键=返回、中键=主页——ControlChannel.keyBack/keyHome 三端已实现
        // （Android KEYCODE_BACK/HOME、鸿蒙 uinput BACK=2/Home=1、iOS 左缘滑动合成
        // / press_button home），按下即触发，不跟 drag/release
        if (e.getButton() == MouseButton.SECONDARY || e.getButton() == MouseButton.MIDDLE) {
            submit(p, e.getButton() == MouseButton.SECONDARY
                    ? controller::keyBack : controller::keyHome);
            return;
        }
        submit(p, () -> {
            if (e.getButton() == MouseButton.PRIMARY) {
                controller.touchDown(p[0], p[1]);
            } else {
                controller.mouseDown(buttonName(e.getButton()), p[0], p[1]);
            }
        });
    }

    private void onDragged(MouseEvent e) {
        if (!pressing) {
            return;
        }
        if (pressingButton == MouseButton.SECONDARY || pressingButton == MouseButton.MIDDLE) {
            return; // 语义键单发，不跟拖拽
        }
        if (syncGeometry()) drag.offer(map(e));
    }

    private void onReleased(MouseEvent e) {
        if (!pressing) {
            return;
        }
        pressing = false;
        if (pressingButton == MouseButton.SECONDARY || pressingButton == MouseButton.MIDDLE) {
            return; // 语义键无 down/up 配对，抬起不发事件
        }
        // Always release a touch begun before a fold, even while a new panel is pending.
        int[] p = syncGeometry() ? map(e) : lastPoint;
        log.debug("mouse {} released scene=({},{}) -> device=({},{})",
                e.getButton(), e.getX(), e.getY(), p[0], p[1]);
        MouseButton btn = pressingButton;
        DragFrame finalMove = drag;
        submit(p, () -> {
            finalMove.run();
            if (btn == MouseButton.PRIMARY) {
                controller.touchUp(p[0], p[1]);
            } else {
                controller.mouseUp(buttonName(btn), p[0], p[1]);
            }
        });
    }

    private void onScroll(ScrollEvent e) {
        if (scrollGuard.getAsBoolean()) return;
        // 松手后 macOS 仍会产生惯性事件，不能再转成新一轮手机拖动。
        if (e.isInertia()) {
            if (scrollPhase == ScrollPhase.ACTIVE || lastTouchScrollNs != 0) finishScroll();
            return;
        }
        if (scrollPhase == ScrollPhase.CANCELLED) return;
        double delta = e.getDeltaY();
        double width = viewWidth.getAsDouble(), height = viewHeight.getAsDouble();
        if (!(width > 0 && height > 0) || !Double.isFinite(delta) || !Double.isFinite(e.getDeltaX())) return;
        if (!syncGeometry()) return;
        int[] p = mapper.toDevice(e.getX(), e.getY(), width, height);
        if (scrollPhase == ScrollPhase.ACTIVE || e.getTouchCount() > 0) {
            if (pressing) return;
            long now = System.nanoTime();
            if (scrollPhase == ScrollPhase.IDLE && now - lastTouchScrollNs > TrackpadGesture.FALLBACK_NS) {
                scrollAxis = ScrollAxis.UNDECIDED;
                scrollX = scrollY = 0;
            }
            lastTouchScrollNs = now;
            double dx = e.getDeltaX();
            if (scrollAxis == ScrollAxis.UNDECIDED) {
                scrollX += dx;
                scrollY += delta;
                if (Math.hypot(scrollX, scrollY) < 4) return;
                scrollAxis = Math.abs(scrollX) > Math.abs(scrollY)
                        ? ScrollAxis.HORIZONTAL : ScrollAxis.VERTICAL;
                dx = scrollX;
                delta = scrollY;
                scrollX = scrollY = 0;
            }
            boolean horizontal = scrollAxis == ScrollAxis.HORIZONTAL;
            double directionDelta = horizontal ? dx : delta;
            if (directionDelta == 0) return;
            // JavaFX 已给出内容位移，按画面缩放还原为手机像素，不叠加滚轮步长或加速。
            double scale = mapper.scale(width, height);
            trackpad.move(p[0], p[1], mapper.displayWidth(), mapper.displayHeight(), directionDelta / scale,
                    horizontal);
            return;
        }
        scrollAxis = ScrollAxis.UNDECIDED;
        if (delta == 0 && e.getDeltaX() != 0) return;
        trackpad.cancel();
        log.debug("scroll delta={} scene=({},{}) -> device=({},{})", delta, e.getX(), e.getY(), p[0], p[1]);
        lastWheelX = p[0];
        lastWheelY = p[1];
        if (delta == 0) {
            submit(p, () -> controller.mouseWheelStop(p[0], p[1]));
            return;
        }
        // 滚轮 tick 合并（Android 廉价事件语义的逼近，2026-12-07）：Android scroll 事件
        // ~0ms/条天然跟手；鸿蒙/iOS 手势模拟同步阻塞 0.3-1.6s，逐格排队会堆积——
        // 「滚轮停了还在滚」「滚速不跟随」「每格都慢」（Pura X 实测）。快速连滚时
        // 累加 tick，执行器空闲才 flush 一次合并值；flush 期间新到的 tick 归入下一轮。
        // 事件→格数折算交给通道（默认 1 事件 = 1 格；鸿蒙按「滚轮节」归一化，0 = 不计格）。
        int units = controller.wheelEventTicks(delta);
        if (units <= 0) {
            return;
        }
        addWheelDelta(delta > 0 ? units : -units);
        if (wheelFlushInFlight.compareAndSet(false, true)) {
            submit(p, this::flushWheel);
        }
    }

    /** 滚轮 tick 入队：反向立即丢弃旧方向待发 tick（减小反转延迟）。 */
    private void addWheelDelta(int d) {
        if (d == 0) {
            return;
        }
        while (true) {
            int cur = pendingWheelTicks.get();
            int next = (cur != 0 && (cur > 0) != (d > 0)) ? d : cur + d;
            if (pendingWheelTicks.compareAndSet(cur, next)) {
                return;
            }
        }
    }

    /** 单方向合并上限（超出部分下一轮 flush 承接，保持滚速跟随不跳页）。 */
    private static final int MAX_WHEEL_MERGE = 4;
    /** 最近滚轮事件的设备坐标（flush 时取用；多个 tick 落点以最新为准）。 */
    private volatile int lastWheelX;
    private volatile int lastWheelY;
    /** 滚轮 tick 累计器（带符号；flush 取走清零）。 */
    private final java.util.concurrent.atomic.AtomicInteger pendingWheelTicks =
            new java.util.concurrent.atomic.AtomicInteger();
    /** flush 单飞标志：保证任意时刻至多一条滚轮手势在队列/执行中。 */
    private final java.util.concurrent.atomic.AtomicBoolean wheelFlushInFlight =
            new java.util.concurrent.atomic.AtomicBoolean();

    /** 执行器线程：取走累计 tick 一次下发；执行中新到的 tick 由本轮尾部再调度承接。 */
    private void flushWheel() {
        try {
            // 只取走本次要发的格数，避免回填旧余量时覆盖刚到的反向手势。
            int ticks, merged;
            do {
                ticks = pendingWheelTicks.get();
                merged = Math.clamp(ticks, -MAX_WHEEL_MERGE, MAX_WHEEL_MERGE);
            } while (!pendingWheelTicks.compareAndSet(ticks, ticks - merged));
            if (merged != 0) {
                controller.mouseWheel(lastWheelX, lastWheelY, merged);
            }
        } catch (RuntimeException ex) {
            log.warn("wheel flush failed: {}", ex.toString());
            pendingWheelTicks.set(0); // 防止持续失败时尾部反复调度空转
        } finally {
            wheelFlushInFlight.set(false);
        }
        // flush 执行期间又来了 tick（快速连滚）→ 续一轮，保滚速跟随
        if (pendingWheelTicks.get() != 0
                && wheelFlushInFlight.compareAndSet(false, true)) {
            controlExecutor.execute(this::flushWheel);
        }
    }

    /** 控制调用串行化提交；异常必须接住——执行器线程的未捕获异常会静默消失。 */
    private void submit(int[] p, Runnable call) {
        activityHook.run();
        controlExecutor.execute(() -> {
            try {
                call.run();
            } catch (RuntimeException ex) {
                log.warn("control call ({},{}) failed: {}", p[0], p[1], ex.toString());
            }
        });
    }

    private static String buttonName(MouseButton b) {
        return switch (b) {
            case SECONDARY -> ControlChannel.MOUSE_RIGHT;
            case MIDDLE -> ControlChannel.MOUSE_MIDDLE;
            default -> ControlChannel.MOUSE_LEFT;
        };
    }
}
