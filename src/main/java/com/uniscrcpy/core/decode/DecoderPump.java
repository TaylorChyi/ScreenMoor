// Modified by ScreenMoor for native AVC, bounded recovery and event-driven frame delivery.
package com.uniscrcpy.core.decode;

import com.uniscrcpy.diag.DiagnosticRegistry;
import com.uniscrcpy.diag.DiagnosticEvent.Type;
import com.uniscrcpy.adapter.FrameSink;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;
import java.awt.image.DataBufferInt;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.ArrayDeque;
import java.util.Queue;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;

/**
 * 解码泵：连接流回调与解码器。
 * - gRPC 线程分离参数集并入队，限制积压数据量，丢帧后恢复参考链。
 * - 单个泵线程依次取帧 → 解码 → 结果放入 latest 槽位（只保留最新一帧）。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class DecoderPump implements FrameSink, AutoCloseable {

    private static final Logger log = LoggerFactory.getLogger(DecoderPump.class);
    private static final int QUEUE_CAPACITY = 8;

    /** 所属设备序列号：用于日志 MDC 标记与诊断打点；独立解码场景（测试）可为 null。 */
    private final String serial;

    /** 有界丢最旧队列逻辑；包可见静态工厂便于测试。 */
    static <T> boolean offerDropOldest(Queue<T> queue, T item, int capacity) {
        if (queue.size() >= capacity) {
            queue.poll();
        }
        return queue.offer(item);
    }

    private final Object queueLock = new Object();
    // Each queued AVC packet references the configuration in force when it arrived.
    // A burst can evict the original header packet without losing the new dimensions.
    private record Packet(byte[] bytes, AvcAccessUnit avc, byte[] sps, byte[] pps, boolean lost, long arrival) {}
    private final Queue<Packet> pending = new ArrayDeque<>(QUEUE_CAPACITY);
    private byte[] sps, pps;
    private int queuedBytes;
    private boolean discontinuity;
    private static final int MAX_AVC_BYTES = 32 * 1024 * 1024;
    private volatile Runnable frameAvailable;
    private final AtomicReference<VideoFrame> latest = new AtomicReference<>();
    private final AtomicLong sequence = new AtomicLong();
    private long discardThrough;
    private final AtomicLong decodedCount = new AtomicLong();
    private final AtomicLong consumedCount = new AtomicLong();
    private final AtomicLong decodeFailedCount = new AtomicLong();
    private final AtomicLong droppedCount = new AtomicLong();
    /** resync 期间被跳过的断链 P 帧数（诊断用）。 */
    private final AtomicLong skippedForResync = new AtomicLong();

    /**
     * h265 resync 门闩：队列丢帧破坏 P 帧参考链后置位，跳过所有 P 帧直到下一个
     * IDR。参考链断裂的 P 帧照解必花屏（avcodec 不硬失败，输出残影
     * ——2026-12-04 Win10/Mac 投屏花屏实测根因）。IDR 到达即清除。
     */
    private volatile boolean resyncH265;

    /** resync 置位时催设备端立即出 IDR 的回调（MirrorSession 接 daemon 流 'K' 通道）。 */
    private volatile Runnable keyframeRequester;

    /** 接线丢帧催帧回调（StreamProvider::requestKeyframe；无通道的实现为空操作）。 */
    public void setKeyframeRequester(Runnable r) {
        this.keyframeRequester = r;
    }

    private final AvcPlayback avc;
    private H265Decoder decoderH265;
    /** 真实显示区像素（iOS daemon 编码 16 对齐帧大于显示区：渲染时裁右/底对齐边）。 */
    private volatile int displayW = -1;
    private volatile int displayH = -1;

    /**
     * 设置真实显示区（H265 解码懒创建时传给解码器）。**已建解码器同步转发**
     * （2026-12-08 iPhone11 黑边根因：未知态自愈环在首帧后才拿到参数，旧实现
     * 只存字段不转发 → 解码器 display 停 -1 → 对齐边永不裁）。convert 内
     * ensureScaler 按裁切后尺寸变化自动重建缩放器。
     */
    public void setDisplaySize(int w, int h) {
        displayW = w;
        displayH = h;
        H265Decoder live = decoderH265;
        if (live != null) {
            live.setDisplaySize(w, h);
        }
    }
    /** 当前解码器创建时使用的参数集（用于检测旋转/分辨率变化引起的参数集更新）。 */
    private byte[] decoderParams;
    /** 设备旋转角度（iOS daemon rotation 元数据；0/90/180/270 顺时针）。 */
    private volatile int rotation;
    private Thread pumpThread;
    private volatile boolean running;
    private volatile Consumer<Throwable> errorHandler = t -> { };
    /** 流就绪回调（gRPC 线程）：会话层用来立刻催 IDR，缩短首帧等待。 */
    private volatile Runnable readyListener = () -> { };
    /**
     * 解码输出尺寸上限 {w, h}（null 或含 0 表示原始尺寸）。窗口视图较小时
     * 让 sws 在 YUV→ARGB 同一次转换里完成降采样，像素搬运量降一个数量级。
     */
    private volatile int[] outputSizeHint;

    public DecoderPump() {
        this(null);
    }

    public DecoderPump(String serial) {
        this(serial, MacVideo.installedLibrary());
    }

    DecoderPump(String serial, java.nio.file.Path library) {
        this.serial = serial;
        avc = new AvcPlayback(library, () -> {
            Runnable request = keyframeRequester;
            if (running && request != null) {
                try { request.run(); }
                catch (RuntimeException ignored) { /* The watchdog handles unavailable phones. */ }
            }
        }, (type, message) -> DiagnosticRegistry.record(serial, type, message));
    }

    public String videoBackend() { return avc.backend(); }

    public void setFrameListener(Runnable listener) { frameAvailable = listener; }

    // A reader must finish copying before the slot it read can be recycled.
    public void withLatestFrame(Consumer<VideoFrame> read) {
        synchronized (latest) {
            var frame = latest.get();
            if (frame != null) read.accept(frame);
        }
    }

    // Guard both the waiting FX callback and packets already being decoded. The
    // sequence lives across reconnects, unlike the per-stream diagnostic counts.
    public void requireFreshFrame() {
        synchronized (latest) {
            discardThrough = sequence.get();
            latest.set(null);
        }
    }

    private void publish(VideoFrame frame) {
        synchronized (latest) {
            if (!running || frame.sequence() <= discardThrough) return;
            latest.set(frame);
            decodedCount.incrementAndGet();
        }
        Runnable notify = frameAvailable;
        if (notify != null) notify.run();
    }

    /** 流异常/结束回调（gRPC 线程调用）；由会话层接管重连。 */
    public void setErrorHandler(Consumer<Throwable> handler) {
        this.errorHandler = handler != null ? handler : t -> { };
    }

    /** 流就绪回调（gRPC 线程调用，必须快且不抛）。 */
    public void setReadyListener(Runnable listener) {
        this.readyListener = listener != null ? listener : () -> { };
    }

    /** 设置解码输出尺寸上限；传 null 恢复原始尺寸。渲染侧按视图大小（×2 超采样）更新。 */
    public void setOutputSizeHint(int[] hint) {
        this.outputSizeHint = hint;
    }

    public synchronized void start() {
        if (running) {
            return;
        }
        if (pumpThread != null && pumpThread.isAlive()) throw new IllegalStateException("Decoder still stopping");
        synchronized (queueLock) {
            pending.clear();
            queuedBytes = 0;
            discontinuity = false;
            sps = pps = null;
            resyncH265 = false;
            running = true;
        }
        pumpThread = new Thread(this::pumpLoop, "decoder-pump");
        pumpThread.setDaemon(true);
        pumpThread.start();
    }

    // ---- FrameSink（gRPC 线程调用，必须快） ----

    @Override
    public void onStreamReady() {
        markSerial();
        log.info("stream ready");
        try {
            readyListener.run();
        } catch (RuntimeException e) {
            log.debug("ready listener failed: {}", e.toString());
        }
    }

    @Override
    public void onH264Frame(byte[] data) {
        markSerial();
        if (!running) return;
        long arrival = sequence.incrementAndGet();
        AvcAccessUnit access;
        try {
            if (data == null || data.length > MAX_AVC_BYTES) throw new IllegalArgumentException();
            access = AvcAccessUnit.parse(data);
        } catch (IllegalArgumentException invalid) {
            DiagnosticRegistry.record(serial, Type.DECODE_FAILURE, "Invalid H.264 packet");
            synchronized (queueLock) {
                droppedCount.incrementAndGet();
                decodeFailedCount.incrementAndGet();
                discontinuity = true;
                queueLock.notify();
            }
            return;
        }
        synchronized (queueLock) {
            if (!running) return;
            byte[] sequence = access.sps(), picture = access.pps();
            if (sequence != null) sps = sequence;
            if (picture != null) pps = picture;
            if (pending.size() >= QUEUE_CAPACITY || queuedBytes + data.length > MAX_AVC_BYTES) {
                droppedCount.addAndGet(pending.size());
                pending.clear();
                queuedBytes = 0;
                discontinuity = true;
            }
            queuedBytes += data.length;
            pending.offer(new Packet(data, access, sps, pps, discontinuity, arrival));
            discontinuity = false;
            queueLock.notify();
        }
    }

    /**
     * H.265/HEVC 帧（daemon screen_stream）。首条消息通常是 VPS/SPS/PPS+IDR 合体，
     * pumpLoop 里先 extractParams 建解码器再整条喂入（参数集带内重发无害）。
     * 未知关键帧性的旧入口按 P 帧处理（resync 时会被门闩跳过）。
     */
    @Override
    public void onH265Frame(byte[] data) {
        onH265Frame(data, false);
    }

    /**
     * 带关键帧标记的 HEVC 入口（daemon 分帧层 type=1/2）。resync 门闩：
     * 丢帧破坏参考链后跳过 P 帧直到 IDR（'K' 已同时催出，通常 1-2 帧内恢复）。
     */
    @Override
    public void onH265Frame(byte[] data, boolean keyframe) {
        markSerial();
        enqueueH265(data, keyframe);
    }

    /**
     * h265 专用入队：参考链保护。IDR 清积压插队头；P 帧在 resync 期间直接跳过；
     * 队满丢帧时全队作废 + 置位 resync + 催 IDR。
     */
    private void enqueueH265(byte[] data, boolean keyframe) {
        synchronized (queueLock) {
            if (!running || data == null) return;
            if (keyframe) {
                // IDR 重建参考链：断链 P 帧全部作废，IDR 插队头立即解码
                pending.clear();
                queuedBytes = 0;
                resyncH265 = false;
                pending.offer(new Packet(data, null, null, null, false, sequence.incrementAndGet()));
                queueLock.notify();
                return;
            }
            if (resyncH265) {
                skippedForResync.incrementAndGet();
                return;
            }
            if (pending.size() >= QUEUE_CAPACITY) {
                pending.clear();
                queuedBytes = 0;
                resyncH265 = true;
                droppedCount.incrementAndGet();
                Runnable r = keyframeRequester;
                if (r != null) {
                    try {
                        r.run();
                    } catch (RuntimeException ignored) {
                        // 催帧通道故障不阻塞读线程
                    }
                }
                queueLock.notify();
                return;
            }
            pending.offer(new Packet(data, null, null, null, false, sequence.incrementAndGet()));
            queueLock.notify();
        }
    }

    @Override
    public void onRotation(int degrees) {
        int d = ((degrees % 360) + 360) % 360;
        if (d != rotation) {
            log.info("[{}] device rotation {} -> {} (帧将旋转到有效方向)", serial, rotation, d);
        }
        rotation = d;
    }

    /**
     * 按设备旋转角度旋转帧像素到有效方向（iOS daemon 始终发竖屏帧，方向由 rotation
     * 元数据表达）。90/270 转置宽高，180 中心翻转。旋转后帧尺寸=有效方向，下游
     * frameHook/窗口跟随/mapper/坐标全部复用横屏机制。
     */
    private VideoFrame rotateFrame(VideoFrame f, int deg) {
        if (deg == 0 || f == null) {
            return f;
        }
        int w = f.width(), h = f.height();
        // 每帧新分配 dst（不可环形复用：FrameRenderer 在 FX 线程异步拷贝 frame.pixels()，
        // 复用缓冲会在拷贝未完成时被泵线程覆盖→花屏，用户实测 2026-12-02）。
        int[] dst = new int[w * h];
        java.nio.IntBuffer src = f.pixels();   // 直读索引，免 src[] 拷贝
        int nw, nh;
        if (deg == 180) {
            nw = w; nh = h;
            for (int y = 0; y < h; y++) {
                for (int x = 0; x < w; x++) {
                    dst[(h - 1 - y) * w + (w - 1 - x)] = src.get(y * w + x);
                }
            }
        } else if (deg == 90) {
            nw = h; nh = w;
            for (int y = 0; y < h; y++) {
                for (int x = 0; x < w; x++) {
                    dst[x * h + (h - 1 - y)] = src.get(y * w + x);
                }
            }
        } else { // 270
            nw = h; nh = w;
            for (int y = 0; y < h; y++) {
                for (int x = 0; x < w; x++) {
                    dst[(w - 1 - x) * h + y] = src.get(y * w + x);
                }
            }
        }
        return new VideoFrame(nw, nh, java.nio.IntBuffer.wrap(dst), f.ptsMicros(), f.sequence());
    }

    /**
     * JPEG 帧路径（go-ios Instruments screenshot 实时 MJPEG）。
     * 走 ImageIO 解码成 ARGB → VideoFrame，直接更新 latest（不走 H.264 泵队列）。
     */
    @Override
    public void onJpegFrame(byte[] data) {
        markSerial();
        long arrival = sequence.incrementAndGet();
        consumedCount.incrementAndGet();
        try {
            BufferedImage img = ImageIO.read(new ByteArrayInputStream(data));
            if (img == null) {
                log.warn("jpeg decode returned null, {} bytes", data.length);
                return;
            }
            // 转 ARGB (JavaFX 兼容)
            BufferedImage argb = img.getType() != BufferedImage.TYPE_INT_ARGB
                    ? new BufferedImage(img.getWidth(), img.getHeight(), BufferedImage.TYPE_INT_ARGB)
                    : img;
            if (argb != img) {
                var graphics = argb.createGraphics();
                try { graphics.drawImage(img, 0, 0, null); }
                finally { graphics.dispose(); }
            }
            int[] pixels = ((DataBufferInt) argb.getRaster().getDataBuffer()).getData();
            VideoFrame f = new VideoFrame(argb.getWidth(), argb.getHeight(),
                    java.nio.IntBuffer.wrap(pixels), System.nanoTime() / 1000L,
                    arrival);
            publish(f);
        } catch (IOException e) {
            decodeFailedCount.incrementAndGet();
            if (running) {
                log.warn("jpeg decode failed: {}", e.toString());
            }
        }
    }

    @Override
    public void onStreamError(Throwable t) {
        markSerial();
        log.warn("stream error: {}", t.toString());
        errorHandler.accept(t);
    }

    @Override
    public void onStreamEnded() {
        markSerial();
        log.info("stream ended");
        stop();
        errorHandler.accept(new StreamEndedException());
    }

    /** gRPC 回调线程打上设备标记（线程可能被多会话复用，每次进入都覆盖）。 */
    private void markSerial() {
        if (serial != null) {
            org.slf4j.MDC.put("serial", serial);
        }
    }

    // ---- 泵线程 ----

    private void pumpLoop() {
        if (serial != null) {
            org.slf4j.MDC.put("serial", serial);
        }
        try {
            decodeLoop();
        } finally {
            avc.reset();
            closeDecoder();
        }
    }

    private void decodeLoop() {
        while (running) {
            Packet chunk = takeChunk();
            if (chunk == null) {
                break;
            }
            try {
                consumedCount.incrementAndGet();
                pumpOne(chunk);
            } catch (RuntimeException e) {
                // 单条消息处理异常不得杀掉泵线程（泵死 = 队列无人消费 =
                // 全部丢帧画面僵死，2026-12 stripParams 越界崩溃教训）
                decodeFailedCount.incrementAndGet();
                if (chunk.avc != null) {
                    DiagnosticRegistry.record(serial, Type.DECODE_FAILURE, e.getClass().getSimpleName());
                    avc.lostReference();
                }
                if (decodeFailedCount.get() == 1) log.warn("Video decode failed: {}", e.toString());
            }
        }
    }

    private void pumpOne(Packet packet) {
        byte[] chunk = packet.bytes;
        if (packet.avc != null) {
            VideoFrame frame = avc.accept(chunk, packet.avc, packet.sps, packet.pps, packet.lost, outputSizeHint);
            if (frame == null && packet.avc.hasPicture()) droppedCount.incrementAndGet();
            if (frame != null) {
                publish(new VideoFrame(frame.width(), frame.height(), frame.pixels(),
                        frame.ptsMicros(), packet.arrival));
            }
            return;
        }
        if (decoderH265 == null) {
            byte[] config = H265Decoder.extractParams(chunk);
            if (config == null) return;
            createDecoderH265(config);
        }
        // 参数集变化（旋转/分辨率）时重建解码器：提取并比对
        byte[] params = H265Decoder.extractParams(chunk);
        if (params != null && !java.util.Arrays.equals(params, decoderParams)) {
            log.info("h265 param sets changed ({} -> {} bytes), recreating decoder",
                    decoderParams == null ? 0 : decoderParams.length, params.length);
            DiagnosticRegistry.record(serial, Type.PARAM_SETS_CHANGED,
                    "H.265 参数集变化，重建解码器");
            closeDecoder();
            createDecoderH265(params);
        }
        // 带内参数集剥除：extradata 已注入，再喂触发多线程传播竞态 → 花屏
        byte[] vcl = H265Decoder.stripParams(chunk);
        if (vcl == null) {
            return; // 纯参数集包，无需解码
        }
        VideoFrame f = tryDecodeH265(vcl);
        if (f != null) {
            VideoFrame oriented = rotateFrame(f, rotation);
            publish(new VideoFrame(oriented.width(), oriented.height(), oriented.pixels(),
                    oriented.ptsMicros(), packet.arrival));
        }
    }

    private void createDecoderH265(byte[] params) {
        decoderH265 = new H265Decoder(params);
        if (displayW > 0 && displayH > 0) {
            decoderH265.setDisplaySize(displayW, displayH);
        }
        decoderParams = params;
        log.info("h265 decoder created with param sets ({} bytes) display={}x{}",
                params.length, displayW, displayH);
        DiagnosticRegistry.record(serial, Type.DECODER_CREATED,
                "HEVC 解码器创建（参数集 " + params.length + " 字节）");
    }

    private VideoFrame tryDecodeH265(byte[] chunk) {
        try {
            int[] hint = outputSizeHint;
            return hint != null && hint.length == 2 && hint[0] > 0 && hint[1] > 0
                    ? decoderH265.decode(chunk, hint[0], hint[1])
                    : decoderH265.decode(chunk);
        } catch (RuntimeException e) {
            decodeFailedCount.incrementAndGet();
            log.warn("h265 decode failed: {}", e.toString());
            DiagnosticRegistry.record(serial, Type.DECODE_FAILURE, e.toString());
            return null;
        }
    }

    private Packet takeChunk() {
        while (running) {
            synchronized (queueLock) {
                if (!running) return null;
                Packet result = pending.poll();
                if (result != null) {
                    if (result.avc != null) queuedBytes -= result.bytes.length;
                    return result;
                }
                if (!discontinuity) {
                    try { queueLock.wait(); }
                    catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                        return null;
                    }
                    continue;
                }
                discontinuity = false;
            }
            avc.lostReference();
        }
        return null;
    }

    /** Metadata snapshot. Use withLatestFrame when reading pixels. */
    public VideoFrame latestFrame() {
        return latest.get();
    }

    public long decodedCount() {
        return decodedCount.get();
    }

    /**
     * 已从流消费的包数（config/参数集/VCL 全计）。看门狗用：静态画面下
     * 帧级多线程解码器（thread_count=4）只收 1 个 keyframe 时不输出帧
     * （需 3-4 包延迟），「解码输出为 0」≠「流已死」。
     */
    public long consumedCount() {
        return consumedCount.get();
    }

    /** 解码失败次数（看门狗判别「解码器坏了」与「静态画面无输出」）。 */
    public long decodeFailedCount() {
        return decodeFailedCount.get();
    }

    public long droppedCount() {
        return droppedCount.get();
    }

    public void stop() {
        synchronized (queueLock) {
            running = false;
            sps = pps = null;
            pending.clear();
            queuedBytes = 0;
            queueLock.notifyAll();
        }
    }

    /** 断流重连：停泵 → 等线程退出 → 释放旧解码器 → 以全新解码器重启。 */
    public synchronized void restart() {
        stop();
        joinPumpThread();
        requireFreshFrame();
        decodedCount.set(0);
        droppedCount.set(0);
        consumedCount.set(0);
        decodeFailedCount.set(0);
        start();
    }

    @Override public synchronized void close() {
        frameAvailable = null;
        stop();
        joinPumpThread();
        latest.set(null);
        // A delayed native call retains its context until the worker exits.
        if (pumpThread == null || !pumpThread.isAlive()) avc.close();
    }

    private void joinPumpThread() {
        if (pumpThread != null && pumpThread != Thread.currentThread()) {
            try {
                pumpThread.join(2000);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
    }

    private void closeDecoder() {
        if (decoderH265 != null) {
            decoderH265.close();
            decoderH265 = null;
        }
        decoderParams = null;
    }
}
