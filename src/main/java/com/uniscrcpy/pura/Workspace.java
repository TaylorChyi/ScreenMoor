package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.VideoConfig;
import com.uniscrcpy.adapter.harmony.*;
import com.uniscrcpy.core.session.SessionManager;
import com.uniscrcpy.device.DeviceInfo;
import com.uniscrcpy.ui.MirrorWindow;
import com.uniscrcpy.util.I18n;
import javafx.application.Application;
import javafx.application.Platform;
import javafx.stage.Stage;
import java.io.IOException;
import java.util.Map;
import java.util.concurrent.*;

/** File and photo service for SwiftUI. Only legacy mirroring starts a JavaFX event loop. */
public final class Workspace extends Application {
    private static volatile Workspace instance;
    private static volatile BlockingQueue<Runnable> queue;
    private static Thread serviceThread;
    private final java.nio.file.Path nativeBinary = NativeMirrorHost.executable();
    private volatile NativeMirrorHost nativeHost;
    private long decoded, dropped;
    private String backend = "pending";

    static void dispatch(Runnable action) {
        var loop = queue;
        if (loop == null) Platform.runLater(action);
        else if (!loop.offer(action)) {
            if (Thread.currentThread() == serviceThread) {
                action.run();
                return;
            }
            // Let the stdio reader back-pressure a busy workspace.
            try {
                while (!instance.closing && !loop.offer(action, 250, TimeUnit.MILLISECONDS)) {
                    // Recheck shutdown even when the queue has no remaining readers.
                }
            }
            catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); }
        }
    }

    static void exit() {
        if (queue == null) Platform.exit();
        else instance.stop();
    }

    static void serve() {
        serviceThread = Thread.currentThread();
        queue = new ArrayBlockingQueue<>(512);
        var service = new Workspace();
        service.start(null);
        try {
            while (!service.closing) queue.take().run();
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        } finally {
            if (!service.closing) service.stop();
        }
    }
    private CompletableFuture<Void> cleanup = CompletableFuture.completedFuture(null);
    private final HdcClient hdc = new HdcClient();
    private final SessionManager sessions = nativeBinary == null ? new SessionManager() : null;
    private final ScheduledExecutorService monitor = Executors.newSingleThreadScheduledExecutor(
            Thread.ofPlatform().name("screenmoor-usb").daemon().factory());
    private final ExecutorService imports = Executors.newSingleThreadExecutor(Thread.ofVirtual().factory());
    private final DesktopBridge host = new DesktopBridge();
    private final ConnectionReport report = new ConnectionReport();
    // With IOKit the Swift host restarts this worker on every attachment change.
    private final boolean nativeUSB = Boolean.getBoolean("screenmoor.nativeUSB");
    private long nextTransportCheck;
    private boolean awaitingFirstGallery;
    private final UsbAttachment attachment = nativeUSB
            ? new UsbAttachment(() -> null) : new UsbAttachment();
    private volatile boolean waitingToMirror;
    private AutoConnect.Focus mirrorBlock;
    private volatile boolean autoDevice;
    private volatile long connectionId;
    private volatile long syncId;
    private volatile long nextScan = Long.MAX_VALUE;
    private Future<?> importing;
    private boolean syncing;
    private boolean multiple;
    private int startupRetries;
    private DeviceInfo phone;
    private DesktopBridge.Details details;
    private volatile MirrorWindow window;
    private boolean dark = "dark".equals(System.getenv("SCREENMOOR_THEME"));
    private LocalWindow control;
    private String mirrorState = "idle";
    private String syncStatus = "等待连接华为手机";
    private String lastCheck = "";
    private boolean transferring;
    private volatile boolean closing;

    @Override public void start(Stage unused) {
        instance = this;
        I18n.setLang(I18n.Lang.parse(System.getenv("SCREENMOOR_LANGUAGE")));
        if (nativeBinary == null) Platform.setImplicitExit(false);
        try {
            control = new LocalWindow(this::handle);
        } catch (IOException e) {
            try { LocalWindow.request(LocalWindow.Action.SHOW); } catch (IOException ignored) {}
            exit();
            return;
        }
        host.start(this::command);
        monitor.scheduleWithFixedDelay(this::detect, 0, 2, TimeUnit.SECONDS);
    }

    private void publish() {
        if (!closing) host.send(new DesktopBridge.State(connectionId,phone == null ? "" : phone.model(),
                phone!=null,autoDevice,multiple,waitingToMirror,mirrorBlock,visibleMirrorState(),syncStatus,syncing,lastCheck,details,
                autoDevice && phone != null ? DesktopBridge.deviceKey(phone.serial()) : null));
    }
    private void message(String text) { host.send(Map.of("notice",text)); }
    private void command(DesktopBridge.Request q) {
        if (closing || q.op()==null) return;
        if (q.op().equals("language-en") || q.op().equals("language-zh")) {
            I18n.setLang(I18n.Lang.parse(q.op().substring("language-".length())));
            if (nativeHost != null) nativeHost.send(Map.of("op","language","english",I18n.lang() == I18n.Lang.EN));
            return;
        }
        if (q.op().equals("theme-dark") || q.op().equals("theme-light")) {
            dark = q.op().equals("theme-dark");
            if (nativeHost != null) nativeHost.send(Map.of("op","theme","dark",dark));
            if (window != null) window.setDark(dark);
            return;
        }
        if (q.session()!=connectionId || phone==null || (DeviceMetrics.isQuery(q.op()) && !autoDevice)) {
            host.fail(q,"连接已改变，请刷新后重试");
            return;
        }
        if (q.op().equals("discard-gallery-index") || q.op().equals("upload-gallery")) {
            awaitingFirstGallery = false;
            host.discardScan();
            if (q.op().equals("discard-gallery-index")) return;
        }
        if (q.op().equals("gallery")) awaitingFirstGallery = false;
        switch (q.op()) {
            case "cancel-transfer" -> host.cancelTransfer(q.id());
            case "resolve-conflict" -> {
                if (nativeHost != null && q.targetName() != null)
                    nativeHost.send(Map.of("op","conflict","token",q.id(),"name",q.targetName(),
                            "multiple","multiple".equals(q.destination())));
                var active = window;
                if (active != null && q.targetName() != null) {
                    active.showTransferConflict(q.id(), q.targetName(), "multiple".equals(q.destination()), (choice, all) -> {
                        if (!closing && window == active && connectionId == q.session())
                            host.send(Map.of("conflictToken", q.id(), "choice", choice, "applyAll", all));
                    });
                }
            }
            case "clear-conflict" -> {
                if (nativeHost != null) nativeHost.send(Map.of("op","clear","token",q.id()));
                if (window != null) window.clearTransferConflict(q.id());
            }
            case "mirror-feedback" -> {
                if (nativeHost != null && q.destination() != null)
                    nativeHost.send(Map.of("op","feedback","text",q.destination()));
                if (window != null && q.destination() != null) window.transferFeedback(q.destination());
            }
            case "start" -> {
                if (nativeHost != null) nativeHost.send(Map.of("op","focus"));
                else if (nativeBinary != null && !transferring && cleanup.isDone()) mirror(false);
                else if (window!=null) window.requestFocus();
                else if (!transferring && cleanup.isDone()) {
                    var selected = phone;
                    monitor.execute(() -> {
                        var focus = AutoConnect.focus(hdc,selected.serial());
                        Workspace.dispatch(() -> {
                            if (closing || phone!=selected || window!=null || transferring || !cleanup.isDone()) return;
                            applyFocus(focus, false);
                        });
                    });
                }
            }
            case "stop" -> handle(LocalWindow.Action.STOP);
            case "sync" -> toggleSync();
            // The import menu must never pause a sync that started since the last UI update.
            case "sync-if-idle" -> startSync("manual");
            case "pause-sync" -> { if (syncing) toggleSync(); }
            default -> {
                // Separate read pools can keep listing and previewing during a transfer.
                boolean transfer = DesktopBridge.transfer(q);
                if (transfer && transferring) { host.fail(q,"请等待传输完成"); return; }
                if (transfer) transferring = true;
                host.submit(q,hdc,phone.serial(),() -> { if (transfer) transferring = false; });
            }
        }
    }

    private void detect() {
        try {
            // IOKit handles physical changes immediately. Check the remaining logical HDC
            // connection less often once it is stable; unlock and photo timers stay responsive.
            boolean changed = false;
            long now = System.nanoTime();
            if (!nativeUSB || !autoDevice || now >= nextTransportCheck) {
                changed = attachment.changed(hdc.listUsbTargets());
                nextTransportCheck = now + TimeUnit.SECONDS.toNanos(12);
            }
            var usb = attachment.current();
            // A phone may become authorized without changing its transport identity.
            if (!changed && (usb.size() != 1 || autoDevice || !AutoConnect.supported(hdc,usb.getFirst()))) {
                if (usb.size() == 1 && autoDevice) {
                    long id = connectionId;
                    var active = window;
                    if (nativeBinary != null) {
                        if (waitingToMirror && nativeHost == null)
                            Workspace.dispatch(() -> autoStart(id));
                    } else if (active != null) {
                        var focus = AutoConnect.focus(hdc,usb.getFirst());
                        Workspace.dispatch(() -> {
                            if (!closing && id == connectionId && window == active && !mirrorState.equals("failed"))
                                updateProtection(active, focus);
                        });
                    } else if (waitingToMirror) {
                        var focus = AutoConnect.focus(hdc,usb.getFirst());
                        Workspace.dispatch(() -> {
                            if (id == connectionId && waitingToMirror && !closing && !transferring &&
                                    cleanup.isDone() && phone != null && window == null) applyFocus(focus, true);
                        });
                    }
                    if (System.nanoTime() >= nextScan)
                        Workspace.dispatch(() -> { if (id == connectionId && !syncing && !closing && System.nanoTime() >= nextScan) startSync("timer"); });
                }
                return;
            }
            var identity = usb.size() == 1 ? AutoConnect.identify(hdc,usb.getFirst()) : null;
            var current = identity == null ? null : identity.device();
            boolean enabled = identity != null && identity.supported();

            Workspace.dispatch(() -> {
                if (closing) return;
                if (nativeHost != null) closeNative();
                if (window != null) window.closeSession();
                connectionId++;
                PhoneFiles.connectionChanged();
                stopSync();
                report.attachment(current != null);
                startupRetries = 0;
                lastCheck = "";
                phone = current;
                details = identity == null ? null : DesktopBridge.Details.from(identity);
                multiple = usb.size()>1;
                autoDevice = enabled;
                waitingToMirror = enabled;
                mirrorBlock = null;
                syncStatus = phone == null ? "等待连接华为手机" : enabled ? "准备同步" : "仅华为手机支持自动同步";
                publish();
                if (enabled) {
                    startSync("connection");
                    if (nativeBinary != null) autoStart(connectionId);
                }
            });
            if (enabled && nativeBinary == null) {
                var focus = AutoConnect.focus(hdc,current.serial());
                Workspace.dispatch(() -> {
                    if (!closing && phone == current && waitingToMirror && !transferring && cleanup.isDone()) applyFocus(focus, true);
                });
            }
        } catch (RuntimeException e) {
            Workspace.dispatch(() -> message("未能识别 USB 设备，正在重试"));
        }
    }

    private void toggleSync() {
        if (syncing) {
            stopSync();
            syncStatus = "本次已暂停，重新连接时自动同步";
            publish();
        } else startSync("manual");
    }

    private void stopSync() {
        awaitingFirstGallery = false;
        host.discardScan();
        syncId++;
        nextScan = Long.MAX_VALUE;
        if (importing != null) importing.cancel(true);
        importing = null;
        syncing = false;
    }

    private void startSync(String trigger) {
        if (phone == null || !autoDevice || syncing || closing) return;
        long token = ++syncId;
        awaitingFirstGallery = trigger.equals("connection");
        host.discardScan();
        String serial = phone.serial();
        syncing = true;
        report.scan(trigger);
        nextScan = Long.MAX_VALUE;
        syncStatus = "正在检查手机图库";
        publish();
        importing = imports.submit(() -> {
            String result;
            try {
                result = PhotoSync.sync(new PhoneGallery(hdc,serial),serial,trigger.equals("manual"),() -> token == syncId,
                        update -> Workspace.dispatch(() -> { if (token == syncId) { syncStatus=update; publish(); } }),
                        items -> Workspace.dispatch(() -> {
                            if (token == syncId && awaitingFirstGallery) host.offerScan(connectionId, items);
                        }));
            } catch (Exception ex) {
                result = "同步中断，请检查 USB 和照片权限后重试";
                System.err.println("ScreenMoor Photos: " + ex.getClass().getSimpleName());
            }
            var text = result;
            Workspace.dispatch(() -> {
                if (token != syncId || closing) return;
                syncing = false;
                syncStatus = text;
                boolean checked = text.startsWith("无新增") || text.startsWith("新增") || text.startsWith("暂无可同步");
                report.finished(checked && !text.contains("待重试"));
                if (checked) lastCheck = report.displayTime();
                publish();
                nextScan = System.nanoTime()+TimeUnit.MINUTES.toNanos(5);
            });
        });
    }

    private String handle(LocalWindow.Action action) {
        if (closing) return "closing";
        if (action == LocalWindow.Action.ACTIVITY) {
            var session = window == null ? null : sessions.active().stream().findFirst().orElse(null);
            var activity = report.snapshot(nativeHost != null ? decoded : session == null ? 0 : session.decodedCount());
            if (nativeHost != null) {
                activity.put("mirrorEngine", "appkit");
                activity.put("videoBackend", backend);
                activity.put("droppedFrames", dropped);
            }
            if (session != null) {
                activity.put("videoBackend", session.videoBackend());
                activity.put("droppedFrames", session.droppedCount());
            }
            return DesktopBridge.JSON.writeValueAsString(activity);
        }
        if (action == LocalWindow.Action.SYNC) return syncStatus;
        if (action == LocalWindow.Action.STATUS) return visibleMirrorState();
        if (action == LocalWindow.Action.STOP) {
            waitingToMirror = false;
            mirrorBlock = null;
            if (nativeHost != null) closeNative();
            else if (window != null) window.closeSession();
            else setCastState("idle");
            return mirrorState;
        }
        if (action == LocalWindow.Action.SHOW) host.send(Map.of("show",true));
        if (action == LocalWindow.Action.START) {
            if (phone == null) return "no_device";
            if (transferring || !cleanup.isDone()) return "busy";
            mirror(false);
        }
        return mirrorState;
    }

    private String visibleMirrorState() {
        if (window != null && mirrorBlock == AutoConnect.Focus.LOCKED) return "locked";
        return window != null && mirrorBlock == AutoConnect.Focus.PROTECTED ? "protected" : mirrorState;
    }

    private void updateProtection(MirrorWindow active, AutoConnect.Focus focus) {
        // A missing response cannot clear a previously confirmed protected screen.
        if (focus == AutoConnect.Focus.UNKNOWN) return;
        var block = focus == AutoConnect.Focus.READY ? null : focus;
        if (block == mirrorBlock) return;
        mirrorBlock = block;
        if (block == AutoConnect.Focus.LOCKED) active.setScreenLocked(true);
        active.setContentProtected(block == AutoConnect.Focus.PROTECTED);
        if (block != AutoConnect.Focus.LOCKED) active.setScreenLocked(false);
        publish();
    }

    private void applyFocus(AutoConnect.Focus focus, boolean automatic) {
        if (focus == AutoConnect.Focus.READY) mirror(automatic);
        else if (mirrorBlock != focus) {
            mirrorBlock = focus;
            publish();
        }
    }

    private void autoStart(long id) {
        if (!closing && id == connectionId && waitingToMirror && nativeHost == null
                && phone != null && !transferring && cleanup.isDone()) mirror(true);
    }

    private void startNative(boolean automatic) {
        if (nativeHost != null) {
            if (!automatic) nativeHost.send(Map.of("op","focus"));
            return;
        }
        long id = connectionId;
        var child = nativeHost = new NativeMirrorHost();
        waitingToMirror = false;
        mirrorBlock = null;
        decoded = dropped = 0;
        backend = "pending";
        report.mirror(automatic);
        setCastState("connecting");
        child.stopped().whenComplete((v, error) -> dispatch(() -> {
            if (closing || nativeHost != child) return;
            nativeHost = null;
            mirrorBlock = null;
            waitingToMirror = error != null && automatic && decoded == 0 && startupRetries++ < 1;
            setCastState(error == null ? "idle" : "failed");
        }));
        child.start(nativeBinary, phone.serial(), automatic, dark, I18n.lang() == I18n.Lang.EN, event -> {
            if (closing || nativeHost != child || id != connectionId) return;
            switch (event.event()) {
                case "state" -> {
                    var state = event.state();
                    mirrorBlock = switch (state) {
                        case "unknown" -> AutoConnect.Focus.UNKNOWN;
                        case "protected" -> AutoConnect.Focus.PROTECTED;
                        case "locked" -> AutoConnect.Focus.LOCKED;
                        default -> null;
                    };
                    waitingToMirror = mirrorBlock != null && decoded == 0;
                    if ("streaming".equals(state)) report.frame();
                    setCastState("unknown".equals(state) ? "connecting" : state);
                }
                case "stats" -> {
                    decoded = event.decoded();
                    dropped = event.dropped();
                    backend = event.backend();
                }
                case "drop" -> host.send(Map.of("droppedPaths",event.paths(),"galleryDrop",event.gallery(),"dropSession",id));
                case "choice" -> host.send(Map.of("conflictToken",event.token(),"choice",event.choice(),"applyAll",event.all()));
            }
        });
    }

    private void closeNative() {
        var child = nativeHost;
        nativeHost = null;
        cleanup = child.stopped();
        setCastState("stopping");
        child.close();
        cleanup.whenComplete((v, error) -> dispatch(() -> {
            if (!closing && nativeHost == null) setCastState("idle");
        }));
    }

    private void mirror(boolean automatic) {
        if (nativeBinary != null) {
            if (phone != null) startNative(automatic);
            return;
        }
        if (window != null) { window.requestFocus(); return; }
        if (phone == null) return;
        waitingToMirror = false;
        mirrorBlock = null;
        var started = window = new MirrorWindow();
        long session = connectionId;
        started.setFileDropHandler((files, gallery) -> {
            if (!closing && window == started && session == connectionId && phone != null)
                host.send(Map.of("droppedPaths", files.stream().map(java.nio.file.Path::toString).toList(),
                        "galleryDrop", gallery, "dropSession", session));
        });
        started.setDark(dark);
        report.mirror(automatic);
        setCastState("connecting");
        started.setOnVideoVerified(() -> {
            if (window != started) return;
            report.frame();
            setCastState("streaming");
        });
        started.setOnNoVideoOutput(() -> {
            if (window == started) setCastState("no_video");
        });
        started.setOnStartupFailure(() -> {
            if (window != started) return;
            updateProtection(started, AutoConnect.Focus.READY);
            setCastState("failed");
            if (automatic && startupRetries++ < 1) {
                waitingToMirror = true;
                started.closeSession();
            }
        });
        started.setOnClosed(() -> {
            if (window != started) return;
            window = null;
            mirrorBlock = null;
            setCastState("stopping");
            cleanup = started.stopped().toCompletableFuture();

            cleanup.whenComplete((v, error) -> Workspace.dispatch(() -> {
                if (closing || window != null) return;
                setCastState("idle");
                if (!transferring && error != null) message("断开异常，请检查 USB 连接");
            }));
        });
        started.open(phone, new VideoConfig(2160, 30, 60, 2000, 1), true, sessions, new HarmonyDeviceAdapter());
    }

    private void setCastState(String state) {
        mirrorState=state;
        publish();
    }

    @Override public void stop() {
        closing = true;
        if (nativeHost != null) closeNative();
        PhoneFiles.connectionChanged();
        if (window != null) window.closeSession();
        stopSync();
        imports.shutdownNow();
        monitor.shutdownNow();
        host.close();
    }

    static void awaitShutdown() {
        Workspace app = instance;
        if (app == null) return;
        try {
            app.imports.awaitTermination(10, TimeUnit.SECONDS);
            app.host.await();
            app.cleanup.get(100, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } catch (ExecutionException | TimeoutException ignored) {
            System.err.println("ScreenMoor: could not confirm device shutdown");
        } finally {
            if (app.control != null) try { app.control.close(); } catch (IOException ignored) {}
        }
    }

}
