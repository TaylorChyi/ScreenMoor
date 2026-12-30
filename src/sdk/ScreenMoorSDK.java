package screenmoor.sdk;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.DataOutputStream;
import java.io.FileDescriptor;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PrintStream;
import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassHierarchyResolver;
import java.lang.classfile.ClassTransform;
import java.lang.classfile.CodeBuilder;
import java.lang.classfile.CodeElement;
import java.lang.classfile.CodeTransform;
import java.lang.classfile.instruction.ConstantInstruction;
import java.lang.classfile.instruction.InvokeInstruction;
import java.lang.constant.ClassDesc;
import java.lang.constant.ConstantDescs;
import java.lang.constant.MethodTypeDesc;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.HashMap;
import java.util.concurrent.atomic.AtomicBoolean;

/** A small, isolated protocol host for the device maker's mirror API. */
public final class ScreenMoorSDK {
    private static final String API = "com.huawei.hosscrcpy.api.";
    private static final int MAX_COMMAND = 4096;
    private static final int MAX_VIDEO_PACKET = 8 * 1024 * 1024;
    private static final int MAX_PREVIEW_PACKET = 2 * 1024 * 1024;

    private final InputStream input;
    private final DataOutputStream output;
    private final Path jar;
    private final AtomicBoolean failed = new AtomicBoolean();
    private final AtomicBoolean closed = new AtomicBoolean();
    private URLClassLoader loader;
    private Object device;
    private volatile Method stop;
    private Method stopPreview;
    private volatile boolean previewStarted;
    private final AtomicBoolean retired = new AtomicBoolean();
    private final AtomicBoolean requestingFrame = new AtomicBoolean();
    private final AtomicBoolean encoderFailureReported = new AtomicBoolean();
    private volatile boolean upgrading;
    private volatile boolean deliveredImage;
    private boolean shared;
    private boolean previewFirst = true;
    private boolean liveImages;
    private volatile boolean previewFailed;
    private volatile boolean videoStarted;
    private int previewCount;
    private boolean open;
    private boolean contactHeld;
    private int contactX;
    private int contactY;

    private ScreenMoorSDK(InputStream input, OutputStream output, Path jar) {
        this.input = new BufferedInputStream(input);
        this.output = new DataOutputStream(new BufferedOutputStream(output, 64 * 1024));
        this.jar = jar;
    }

    /** Called by the bundled launcher; stdout is reserved for binary protocol records. */
    public static void main(String[] args) {
        if (args.length != 1 || !"--mirror-sdk".equals(args[0])) System.exit(2);
        OutputStream protocol = new FileOutputStream(FileDescriptor.out);
        System.setOut(new PrintStream(OutputStream.nullOutputStream()));
        System.setErr(new PrintStream(OutputStream.nullOutputStream()));
        try {
            String configured = System.getProperty("screenmoor.sdk.jar", "");
            Path jar = Path.of(configured);
            if (!jar.isAbsolute() || !Files.isRegularFile(jar))
                throw new IOException("device SDK unavailable");
            ScreenMoorSDK host = new ScreenMoorSDK(System.in, protocol, jar);
            // A user can close the preview while startCaptureScreen is still
            // blocking the command loop. Honour the parent's bounded SIGTERM
            // fallback too, using the same idempotent device cleanup as EOF.
            Runtime.getRuntime().addShutdownHook(new Thread(host::close, "screenmoor-sdk-exit"));
            // Initialise the local API classes while the parent verifies USB and privacy.
            // No SDK instance, serial or connection exists until the open request.
            host.prepare();
            host.run();
        } catch (Throwable failure) {
            try { writeRecord(protocol, 3, null); } catch (IOException ignored) { }
        }
        // The vendor library may retain non-daemon threads after stopping capture.
        System.exit(0);
    }

    /** Testable protocol loop, independent of a phone and the application UI. */
    static void run(InputStream input, OutputStream output, Path jar) throws IOException {
        new ScreenMoorSDK(input, output, jar).run();
    }

    private void run() throws IOException {
        try {
            while (!closed.get() && !failed.get()) {
                String line = readLine();
                if (line == null) return;
                Command command = Command.parse(line);
                if (!open) {
                    liveImages = command.op().equals("images");
                    if (!liveImages && !command.op().equals("open")) throw new IOException("first command must open");
                    open(command);
                } else if (command.op().equals("close")) {
                    return;
                } else {
                    control(command);
                }
            }
        } catch (ReflectiveOperationException | RuntimeException error) {
            error();
        } catch (IOException error) {
            error();
        } finally {
            close();
        }
    }

    private String readLine() throws IOException {
        byte[] data = new byte[MAX_COMMAND];
        int count = 0;
        int next;
        while ((next = input.read()) != -1 && next != '\n') {
            if (count == data.length) throw new IOException("command exceeds limit");
            data[count++] = (byte) next;
        }
        if (next == -1 && count == 0) return null;
        try {
            return StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(data, 0, count)).toString();
        } catch (CharacterCodingException invalid) {
            throw new IOException("invalid command encoding", invalid);
        }
    }

    private void prepare() throws IOException, ReflectiveOperationException {
        if (loader != null) return;
        if (!Files.isRegularFile(jar)) throw new IOException("device SDK unavailable");
        URL url = jar.toUri().toURL();
        SessionLoader session = new SessionLoader(url);
        loader = session;
        try {
            Class.forName(API + "HosRemoteDevice", true, loader).getMethods();
            shared = session.supportsSharing();
        } catch (LinkageError | RuntimeException incompatible) {
            session.close();
            loader = new URLClassLoader(new URL[]{url}, ClassLoader.getPlatformClassLoader());
        }
        Class.forName(API + "HosRemoteConfig", true, loader).getMethods();
        Class.forName(API + "HosRemoteDevice", true, loader).getMethods();
        loader.loadClass(API + "ScreenCapCallback").getMethods();
    }

    // The pinned 1.0.20-beta video entry point reopens all three UiTest
    // forwards, even on a device already streaming images. Apply the same
    // running check as its image entry point, only to this in-memory class.
    // Never rewrite the JAR or change device, agent or permission checks.
    static final class SessionLoader extends URLClassLoader {
        private static final String DEVICE = API + "HosRemoteDevice";
        private static final String DIGEST = "d29cee42edb7b5260682905e4f6eca1ac37497657404498d5725abfadcfeb4dc";
        private static final String SERVICE_DIGEST = "100aabeb857c2f358214e29ec6e89d747adfcf51463852c0a9a35839edb45047";
        private boolean supported;

        // Keep gRPC and the small stream adapter in this loader. The parent
        // protocol host and Java-free builds never depend on gRPC.
        SessionLoader(URL jar) {
            super(new URL[]{jar, ScreenMoorSDK.class.getProtectionDomain().getCodeSource().getLocation()},
                    ClassLoader.getPlatformClassLoader());
        }
        boolean supportsSharing() { return supported; }

        private void signalStream(String operation) {
            if (supported) {
                try { loadClass("screenmoor.sdk.ScreenMoorStream").getMethod(operation).invoke(null); }
                catch (ReflectiveOperationException | LinkageError ignored) { }
            }
        }
        void stopping() { signalStream("stop"); }
        void prepareTransport() { signalStream("prepare"); }

        @Override protected Class<?> findClass(String name) throws ClassNotFoundException {
            if (!name.equals(DEVICE)) return super.findClass(name);
            try (InputStream stream = getResourceAsStream(name.replace('.', '/') + ".class");
                 InputStream service = getResourceAsStream((API + "b").replace('.', '/') + ".class")) {
                if (stream != null && service != null) {
                    byte[] original = stream.readNBytes(128 * 1024);
                    MessageDigest hash = MessageDigest.getInstance("SHA-256");
                    byte[] controls = service.readNBytes(128 * 1024);
                    if (DIGEST.equals(HexFormat.of().formatHex(hash.digest(original))) &&
                            SERVICE_DIGEST.equals(HexFormat.of().formatHex(hash.digest(controls)))) {
                        byte[] updated = adapt(original);
                        byte[] bounded = adaptControls(controls);
                        defineClass(API + "b", bounded, 0, bounded.length);
                        Class<?> result = defineClass(name, updated, 0, updated.length);
                        supported = true;
                        return result;
                    }
                }
            } catch (IOException | NoSuchAlgorithmException | IllegalArgumentException unavailable) {
                // Unknown or unsupported SDKs use the original isolated bridges.
            }
            return super.findClass(name);
        }

        // In this version the control reply reader handles a timeout by
        // restarting UiTest and running a blocking JPEG loop on its caller.
        // That caller is also the only consumer of touch, Home and close.
        // Keep the SDK's command writer. On a failed exchange try one new
        // connection to its existing forward before the full SDK recovery.
        private byte[] adaptControls(byte[] bytes) {
            ClassFile files = ClassFile.of(ClassFile.ClassHierarchyResolverOption.of(
                    ClassHierarchyResolver.ofResourceParsing(this)));
            ClassDesc service = ClassDesc.of(API + "b");
            ClassDesc stream = ClassDesc.of("screenmoor.sdk.ScreenMoorStream");
            ClassDesc socket = ClassDesc.of("java.net.Socket");
            ClassDesc buffer = ConstantDescs.CD_byte.arrayType();
            int[] edits = {0, 0};
            var control = ClassTransform.transformingMethodBodies(
                    m -> m.methodName().equalsString("c") &&
                            m.methodType().equalsString("(Ljava/lang/String;)Ljava/lang/String;"),
                    (code, op) -> {
                        if (!(op instanceof InvokeInstruction call) || !call.owner().asSymbol().equals(service)) {
                            code.with(op);
                        } else if (call.name().equalsString("q") && call.type().equalsString("()Ljava/lang/String;")) {
                            code.getfield(service, "u", socket).aload(0).getfield(service, "R", buffer)
                                    .invokestatic(stream, "controlReply",
                                            MethodTypeDesc.of(ConstantDescs.CD_String, socket, buffer));
                            edits[0]++;
                        } else if (call.name().equalsString("t") && call.type().equalsString("()V")) {
                            var rebuild = code.newLabel();
                            var done = code.newLabel();
                            code.dup().getfield(service, "u", socket)
                                    .invokestatic(stream, "restoreControl", MethodTypeDesc.of(socket, socket))
                                    .dup().ifnull(rebuild).putfield(service, "u", socket).goto_(done)
                                    .labelBinding(rebuild).pop().with(op).labelBinding(done);
                            edits[1]++;
                        } else code.with(op);
                    });
            byte[] result = files.transformClass(files.parse(bytes), control);
            for (int count : edits) if (count != 1) throw new IllegalArgumentException("unexpected control layout");
            return result;
        }

        private byte[] adapt(byte[] bytes) {
            ClassFile files = ClassFile.of(ClassFile.ClassHierarchyResolverOption.of(
                    ClassHierarchyResolver.ofResourceParsing(this)));
            ClassDesc service = ClassDesc.of(API + "b");
            ClassDesc stream = ClassDesc.of("screenmoor.sdk.ScreenMoorStream");
            int[] edits = new int[5];
            // Resolve the same per-open read-only probes as the connector
            // without launching a new shell for each metadata lookup.
            var metadata = ClassTransform.transformingMethodBodies(
                    m -> m.methodName().equalsString("executeShellCommand") &&
                            m.methodType().equalsString("(Ljava/lang/String;I)Ljava/lang/String;"),
                    new CodeTransform() {
                        @Override public void atStart(CodeBuilder code) {
                            var normal = code.newLabel();
                            code.aload(1).invokestatic(stream, "probe",
                                    MethodTypeDesc.of(ConstantDescs.CD_String, ConstantDescs.CD_String))
                                    .dup().ifnull(normal).areturn().labelBinding(normal).pop();
                            edits[4]++;
                        }
                        @Override public void accept(CodeBuilder code, CodeElement op) { code.with(op); }
                    });
            var reuse = ClassTransform.transformingMethodBodies(
                    m -> m.methodName().equalsString("l") && m.methodType().equalsString("()V"),
                    (code, op) -> {
                        if (op instanceof InvokeInstruction call && call.owner().asSymbol().equals(service)
                                && call.name().equalsString("a") && call.type().equalsString("()V")) {
                            var init = code.newLabel();
                            var done = code.newLabel();
                            code.dup().invokevirtual(service, "b", MethodTypeDesc.of(ConstantDescs.CD_boolean))
                                    .ifeq(init).pop().goto_(done).labelBinding(init).with(op).labelBinding(done);
                            edits[0]++;
                        } else code.with(op);
                    });
            // Start building gRPC while the phone finishes encoder setup.
            var overlap = ClassTransform.transformingMethodBodies(
                    m -> m.methodName().equalsString("c") &&
                            m.methodType().equalsString("(Lcom/huawei/hosscrcpy/api/ScreenCapCallback;)V"),
                    (code, op) -> {
                        if (op instanceof ConstantInstruction c && Long.valueOf(1000).equals(c.constantValue())) {
                            code.loadConstant(0L);
                            edits[1]++;
                        } else if (op instanceof InvokeInstruction call &&
                                call.owner().asSymbol().equals(ClassDesc.of("io.grpc.stub.ClientCalls")) &&
                                call.name().equalsString("blockingServerStreamingCall")) {
                            code.invokestatic(stream, "open", call.typeSymbol());
                            edits[2]++;
                        } else code.with(op);
                    });
            // A blocked unary call must release the single-flight IDR slot
            // before the next request. Leave the SDK's recovery timer intact.
            var idr = ClassTransform.transformingMethodBodies(
                    m -> m.methodName().equalsString("requestIDRFrame") && m.methodType().equalsString("()V"),
                    (code, op) -> {
                        code.with(op);
                        if (op instanceof InvokeInstruction call && call.name().equalsString("getCallOptions") &&
                                call.type().equalsString("()Lio/grpc/CallOptions;")) {
                            var options = ClassDesc.of("io.grpc.CallOptions");
                            code.invokestatic(stream, "idr", MethodTypeDesc.of(options, options));
                            edits[3]++;
                        }
                    });
            byte[] result = files.transformClass(files.parse(bytes), reuse.andThen(overlap).andThen(idr).andThen(metadata));
            for (int count : edits) if (count != 1) throw new IllegalArgumentException("unexpected SDK layout");
            return result;
        }
    }

    private void open(Command command) throws IOException, ReflectiveOperationException {
        String serial = command.serial();
        String hdc = command.hdc();
        if (serial == null || !serial.matches("[A-Za-z0-9_-]{8,128}") || hdc == null)
            throw new IOException("invalid device identity");
        Path hdcPath = Path.of(hdc);
        if (!hdcPath.isAbsolute() || !Files.isRegularFile(hdcPath) || !Files.isExecutable(hdcPath))
            throw new IOException("invalid device connector");
        int scale = command.scale() == null ? 1 : command.scale();
        if (scale < 1 || scale > 8) throw new IOException("invalid video scale");
        int preview = command.preview() == null ? 0 : command.preview();
        if (preview != 0 && preview != 1) throw new IOException("invalid preview mode");
        prepare();
        Class<?> configClass = loader.loadClass(API + "HosRemoteConfig");
        Class<?> deviceClass = loader.loadClass(API + "HosRemoteDevice");
        Class<?> callbackClass = loader.loadClass(API + "ScreenCapCallback");
        Method startPreview = null;
        if (preview == 1 || liveImages) {
            try {
                startPreview = deviceClass.getMethod("startImageScreenCapture", callbackClass);
                stopPreview = deviceClass.getMethod("stopImageScreenCapture");
                configClass.getMethod("setImageScaleSize", float.class);
            } catch (NoSuchMethodException unavailable) {
                startPreview = null;
                stopPreview = null;
            }
        }
        Object config = configClass.getConstructor(String.class).newInstance(serial);
        configClass.getMethod("setHdcPath", String.class).invoke(config,
                System.getProperty("screenmoor.sdk.connector", hdcPath.toString()));
        configClass.getMethod("setFrameRate", int.class).invoke(config, 60);
        configClass.getMethod("setBitRate", int.class).invoke(config, 30);
        configClass.getMethod("setIFrameInterval", int.class).invoke(config, 2000);
        configClass.getMethod("setScale", int.class).invoke(config, scale);
        if (startPreview != null) {
            try { configClass.getMethod("setImageScaleSize", float.class).invoke(config, liveImages ? 0.5f : 0.35f); }
            catch (ReflectiveOperationException | RuntimeException unavailable) {
                startPreview = null;
                stopPreview = null;
            }
        }
        device = deviceClass.getConstructor(configClass).newInstance(config);
        stop = deviceClass.getMethod("stopCaptureScreen");
        if (startPreview != null) {
            Object imageCallback = Proxy.newProxyInstance(loader, new Class<?>[]{callbackClass},
                    (proxy, method, arguments) -> {
                        switch (method.getName()) {
                            case "onData" -> preview((ByteBuffer) arguments[0]);
                            case "onException" -> { previewFailed = true; if (liveImages && !retired.get()) error(); }
                            default -> { }
                        }
                        return null;
                    });
            if (closed.get()) return;
            if (liveImages && shared && loader instanceof SessionLoader session) {
                record(6, null);
                // Resolve gRPC providers during the first UiTest handshake,
                // without opening an encoder or connecting to any port.
                Thread.ofPlatform().daemon().name("screenmoor-channel-prep").start(session::prepareTransport);
            }
            try { startPreview.invoke(device, imageCallback); previewStarted = true; }
            catch (ReflectiveOperationException | RuntimeException unavailable) { previewFailed = true; }
        }
        if (liveImages) {
            if (!previewStarted || previewFailed) throw new IOException("image stream unavailable");
            open = true;
            return;
        }
        startVideo();
        open = true;
    }

    private void startVideo() throws ReflectiveOperationException {
        Class<?> callbackClass = loader.loadClass(API + "ScreenCapCallback");
        Object callback = Proxy.newProxyInstance(loader, new Class<?>[]{callbackClass},
                (proxy, method, arguments) -> {
                    switch (method.getName()) {
                        case "onData" -> video((ByteBuffer) arguments[0]);
                        case "onReady" -> record(2, null);
                        case "onException" -> videoFailure();
                        default -> { }
                    }
                    return null;
                });
        if (closed.get()) return;
        device.getClass().getMethod("startCaptureScreen", callbackClass).invoke(device, callback);
    }

    private void videoFailure() {
        if (!liveImages || retired.get() || previewFailed) error();
        else if (shared && upgrading && !videoStarted && encoderFailureReported.compareAndSet(false, true)) {
            // The JPEG stream and its control socket are still usable. Let
            // the session apply its one HD retry without reporting a dead device.
            record(10, null);
        }
    }

    private void retirePreview() {
        if (previewStarted && retired.compareAndSet(false, true)) {
            try { stopPreview.invoke(device); } catch (ReflectiveOperationException | RuntimeException ignored) { }
        }
    }

    // Use the same authenticated UiTest request channel as rotation and
    // touch, serialized with them on the command thread. No caller-provided
    // method names, arguments or text enter this request.
    private void navigation(boolean home) {
        boolean dispatched = false;
        try {
            var field = device.getClass().getDeclaredField("I");
            field.setAccessible(true);
            Object service = field.get(device);
            Method send = service.getClass().getDeclaredMethod("c", String.class);
            send.setAccessible(true);
            String request = """
                    {"module":"com.ohos.devicetest.hypiumApiHelper","method":"callHypiumApi","params":{"api":"Driver.%s","args":[],"this":"Driver#0"}}""";
            String message = request.formatted(home ? "pressHome" : "pressBack");
            dispatched = true;
            String reply = (String) send.invoke(service, message);
            boolean accepted = reply != null && reply.contains("\"result\"") && !reply.contains("\"exception\"");
            record(accepted ? 7 : 9, null);
        } catch (ReflectiveOperationException | RuntimeException unavailable) {
            // Only failure before invocation permits a retry over HDC.
            record(dispatched ? 9 : 8, null);
        }
    }

    private void control(Command command) throws ReflectiveOperationException, IOException {
        String op = command.op();
        switch (op) {
            case "home", "back" -> {
                if (!shared || !liveImages || !deliveredImage) throw new IOException("invalid navigation");
                navigation(op.equals("home"));
            }
            case "upgrade" -> {
                if (!shared || !liveImages || !deliveredImage || upgrading)
                    throw new IOException("invalid upgrade");
                upgrading = true;
                // Keep reading touch events while the encoder starts.
                Thread.ofPlatform().daemon().name("screenmoor-encoder").start(() -> {
                    try { startVideo(); }
                    catch (ReflectiveOperationException | RuntimeException unavailable) { videoFailure(); }
                });
            }
            case "retire" -> {
                if (!upgrading || !videoStarted) throw new IOException("invalid handoff");
                retirePreview();
            }
            case "down", "move", "up" -> {
                if (command.x() == null || command.y() == null || command.x() < 0 || command.y() < 0 ||
                        command.x() > 32767 || command.y() > 32767) throw new IOException("invalid coordinates");
                String name = switch (op) {
                    case "down" -> "onTouchDown";
                    case "move" -> "onTouchMove";
                    default -> "onTouchUp";
                };
                device.getClass().getMethod(name, int.class, int.class)
                        .invoke(device, command.x(), command.y());
                if (op.equals("down")) contactHeld = true;
                if (contactHeld) {
                    contactX = command.x();
                    contactY = command.y();
                }
                if (op.equals("up")) contactHeld = false;
            }
            case "keyframe" -> {
                Method request = device.getClass().getMethod("requestIDRFrame");
                if (!shared) request.invoke(device);
                else if (requestingFrame.compareAndSet(false, true)) {
                    // The encoder RPC can block until the first video packet.
                    // Never queue touch, navigation or close behind it.
                    Thread.ofPlatform().daemon().name("screenmoor-idr").start(() -> {
                        try { if (!closed.get()) request.invoke(device); }
                        catch (ReflectiveOperationException | RuntimeException ignored) { }
                        finally { requestingFrame.set(false); }
                    });
                }
            }
            case "horizontal" -> device.getClass().getMethod("setRotationHorizontal").invoke(device);
            case "vertical" -> device.getClass().getMethod("setRotationVertical").invoke(device);
            default -> throw new IOException("unsupported command");
        }
    }

    private synchronized void preview(ByteBuffer encoded) {
        if (previewFirst) {
            previewFirst = false;
            if (encoded != null && encoded.remaining() == 36) return;
        }
        if (previewFailed || retired.get() || !liveImages && videoStarted || closed.get() || failed.get() ||
                (!liveImages && previewCount >= 3) || encoded == null || encoded.remaining() < 5 ||
                encoded.remaining() > MAX_PREVIEW_PACKET) return;
        ByteBuffer frame = encoded.duplicate();
        int start = frame.position(), end = frame.limit();
        // Some SDK builds append one transport byte after the JPEG EOI.
        // Strip exactly that byte, keeping the wire format a complete JPEG.
        if ((frame.get(end - 3) & 0xff) == 0xff && (frame.get(end - 2) & 0xff) == 0xd9) {
            frame.limit(--end);
        }
        if ((frame.get(start) & 0xff) != 0xff || (frame.get(start + 1) & 0xff) != 0xd8 ||
                (frame.get(start + 2) & 0xff) != 0xff || (frame.get(end - 2) & 0xff) != 0xff ||
                (frame.get(end - 1) & 0xff) != 0xd9) return;
        byte[] bytes = new byte[frame.remaining()];
        frame.get(bytes);
        if (!liveImages) previewCount++;
        deliveredImage = true;
        record(liveImages ? 5 : 4, bytes);
    }

    private synchronized void video(ByteBuffer encoded) {
        // An empty startup callback has no AVC to decode. Keep the image
        // channel alive and let the existing first-video deadline apply.
        if (!videoStarted && encoded != null && !encoded.hasRemaining()) return;
        if (encoded == null || encoded.remaining() < 1 || encoded.remaining() > MAX_VIDEO_PACKET) {
            error();
            return;
        }
        videoStarted = true;
        byte[] bytes = new byte[encoded.remaining()];
        encoded.duplicate().get(bytes);
        record(1, bytes);
    }

    private synchronized void record(int type, byte[] payload) {
        if (closed.get() || failed.get() && type != 3) return;
        try {
            output.writeByte(type);
            output.writeInt(payload == null ? 0 : payload.length);
            if (payload != null) output.write(payload);
            output.flush();
        } catch (IOException unavailable) {
            failed.set(true);
            try { input.close(); } catch (IOException ignored) { }
        }
    }

    private void error() {
        if (failed.compareAndSet(false, true)) {
            record(3, null);
            try { input.close(); } catch (IOException ignored) { }
        }
    }

    private static void writeRecord(OutputStream output, int type, byte[] payload) throws IOException {
        DataOutputStream data = new DataOutputStream(output);
        data.writeByte(type);
        data.writeInt(payload == null ? 0 : payload.length);
        if (payload != null) data.write(payload);
        data.flush();
    }

    private void close() {
        // EOF and the JVM shutdown hook can overlap. The hook must not return
        // while the command loop is still releasing the phone's encoder.
        synchronized (closed) {
            if (closed.compareAndSet(false, true)) stopDevice();
        }
    }

    private void stopDevice() {
        if (loader instanceof SessionLoader session) session.stopping();
        if (stop != null && device != null) {
            Object currentDevice = device;
            Method stopCapture = stop;
            boolean releaseContact = contactHeld;
            int releaseX = contactX;
            int releaseY = contactY;
            Thread stopper = new Thread(() -> {
                if (releaseContact) {
                    try { currentDevice.getClass().getMethod("onTouchUp", int.class, int.class)
                            .invoke(currentDevice, releaseX, releaseY); }
                    catch (Throwable ignored) { }
                }
                retirePreview();
                // The vendor's global video stop also shuts down other encoders on this
                // device. The temporary image-only session owns no video encoder.
                if (!liveImages || upgrading) {
                    try { stopCapture.invoke(currentDevice); } catch (Throwable ignored) { }
                }
            }, "screenmoor-sdk-stop");
            stopper.setDaemon(true);
            stopper.start();
            try { stopper.join(2000); } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
            if (stopper.isAlive()) stopper.interrupt();
        }
        if (loader != null) {
            try { loader.close(); } catch (IOException ignored) { }
        }
        try { input.close(); } catch (IOException ignored) { }
        try { output.close(); } catch (IOException ignored) { }
    }

    private record Command(String op, String serial, String hdc, Integer x, Integer y,
                           Integer scale, Integer preview) {
        static Command parse(String json) throws IOException {
            Parser parser = new Parser(json);
            Map<String, Object> fields = parser.object();
            Object operation = fields.get("op");
            if (!(operation instanceof String op)) throw new IOException("missing operation");
            for (String name : fields.keySet())
                if (!List.of("op", "serial", "hdc", "x", "y", "scale", "preview").contains(name))
                    throw new IOException("unknown command field");
            if (fields.get("serial") != null && !(fields.get("serial") instanceof String) ||
                    fields.get("hdc") != null && !(fields.get("hdc") instanceof String) ||
                    fields.get("x") != null && !(fields.get("x") instanceof Integer) ||
                    fields.get("y") != null && !(fields.get("y") instanceof Integer) ||
                    fields.get("scale") != null && !(fields.get("scale") instanceof Integer) ||
                    fields.get("preview") != null && !(fields.get("preview") instanceof Integer))
                throw new IOException("wrong command field type");
            return new Command(op, (String) fields.get("serial"), (String) fields.get("hdc"),
                    (Integer) fields.get("x"), (Integer) fields.get("y"),
                    (Integer) fields.get("scale"), (Integer) fields.get("preview"));
        }
    }

    /** Strict bounded parser for flat JSON command objects. */
    private static final class Parser {
        private final String json;
        private int at;
        Parser(String json) { this.json = json; }
        Map<String, Object> object() throws IOException {
            Map<String, Object> result = new HashMap<>();
            spaces(); take('{'); spaces();
            if (peek('}')) { at++; return result; }
            while (true) {
                String key = string(); spaces(); take(':'); spaces();
                Object value = peek('"') ? string() : number();
                if (result.putIfAbsent(key, value) != null) throw new IOException("duplicate command field");
                spaces();
                if (peek('}')) { at++; break; }
                take(','); spaces();
            }
            spaces();
            if (at != json.length()) throw new IOException("trailing command data");
            return result;
        }
        private int number() throws IOException {
            int begin = at;
            if (peek('-')) at++;
            while (at < json.length() && Character.isDigit(json.charAt(at))) at++;
            try { return Integer.parseInt(json.substring(begin, at)); }
            catch (NumberFormatException invalid) { throw new IOException("invalid command number", invalid); }
        }
        private String string() throws IOException {
            take('"');
            StringBuilder value = new StringBuilder();
            while (at < json.length()) {
                char ch = json.charAt(at++);
                if (ch == '"') return value.toString();
                if (ch < 0x20) throw new IOException("invalid string character");
                if (ch == '\\') {
                    if (at == json.length()) throw new IOException("incomplete escape");
                    ch = json.charAt(at++);
                    ch = switch (ch) {
                        case '"', '\\', '/' -> ch;
                        case 'b' -> '\b'; case 'f' -> '\f'; case 'n' -> '\n';
                        case 'r' -> '\r'; case 't' -> '\t';
                        case 'u' -> unicode();
                        default -> throw new IOException("invalid escape");
                    };
                }
                value.append(ch);
            }
            throw new IOException("unfinished string");
        }
        private char unicode() throws IOException {
            if (at + 4 > json.length()) throw new IOException("incomplete unicode escape");
            try { return (char) Integer.parseInt(json.substring(at, at += 4), 16); }
            catch (NumberFormatException invalid) { throw new IOException("invalid unicode escape", invalid); }
        }
        private void spaces() { while (at < json.length() && Character.isWhitespace(json.charAt(at))) at++; }
        private boolean peek(char value) { return at < json.length() && json.charAt(at) == value; }
        private void take(char value) throws IOException {
            if (!peek(value)) throw new IOException("invalid command syntax");
            at++;
        }
    }
}
