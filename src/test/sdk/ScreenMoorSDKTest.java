package screenmoor.sdk;

import javax.tools.ToolProvider;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.lang.reflect.Field;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.jar.JarEntry;
import java.util.jar.JarOutputStream;

/** Standalone protocol test that compiles a tiny device SDK fixture in target/. */
public final class ScreenMoorSDKTest {
    private ScreenMoorSDKTest() { }

    private record Record(int type, byte[] payload) { }

    private static long checkLoader(Path jar, boolean expected) throws Exception {
        try (var loader = new ScreenMoorSDK.SessionLoader(jar.toUri().toURL())) {
            // Resolve the adapter before running the local control fixture.
            Class.forName("com.huawei.hosscrcpy.api.HosRemoteDevice", false, loader).getMethods();
            expect(loader.supportsSharing() == expected, "shared session adapter selection");
            if (expected) {
                Class<?> stream = loader.loadClass("screenmoor.sdk.ScreenMoorStream");
                Class<?> options = loader.loadClass("io.grpc.CallOptions");
                stream.getMethod("open", loader.loadClass("io.grpc.Channel"),
                        loader.loadClass("io.grpc.MethodDescriptor"), options, Object.class);
                stream.getMethod("idr", options);
                return checkControlHandoff(loader);
            }
            return 0;
        }
    }

    private static Field field(Object target, String name) throws Exception {
        Field field = target.getClass().getDeclaredField(name);
        field.setAccessible(true);
        return field;
    }

    // The actual pinned SDK, a synthetic target and a loopback peer. No HDC
    // process, display capture, connected phone or external network is needed.
    private static long checkControlHandoff(ScreenMoorSDK.SessionLoader loader) throws Exception {
        Class<?> config = loader.loadClass("com.huawei.hosscrcpy.api.HosRemoteConfig");
        Object options = config.getConstructor(String.class).newInstance("TEST12345");
        config.getMethod("setHdcPath", String.class).invoke(options, "/usr/bin/false");
        Class<?> type = loader.loadClass("com.huawei.hosscrcpy.api.HosRemoteDevice");
        Object device = type.getConstructor(config).newInstance(options);
        Object service = field(device, "I").get(device);
        Field control = field(service, "u");
        try (var server = new ServerSocket(0, 2, InetAddress.getLoopbackAddress());
             var initial = new Socket(server.getInetAddress(), server.getLocalPort());
             var silent = server.accept()) {
            server.setSoTimeout(1500);
            silent.setSoTimeout(1500);
            control.set(service, initial);
            // Connected, UiTest running and image capture previously started.
            for (String flag : List.of("F", "G", "U")) field(service, flag).setBoolean(service, true);
            long start = System.nanoTime();
            type.getMethod("stopImageScreenCapture").invoke(device);
            long elapsed = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start);
            expect(elapsed < 1500, "retiring a silent preview must return to the command loop");
            expect(initial.isClosed(), "discard the channel with a missing reply");
            String first = new String(silent.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            expect(first.contains("stopCaptureScreen"), "preview stop requested");
            try (var recovered = (Socket) control.get(service); var peer = server.accept()) {
                peer.setSoTimeout(1500);
                expect(recovered != initial && recovered.getPort() == initial.getPort(), "reuse control forward");
                byte[] reply = "{\"result\":true}".getBytes(StandardCharsets.UTF_8);
                for (String action : List.of("Down", "Move", "Up")) {
                    peer.getOutputStream().write(reply);
                    type.getMethod("onTouch" + action, int.class, int.class)
                            .invoke(device, action.equals("Down") ? 12 : 80, 24);
                }
                var send = service.getClass().getDeclaredMethod("c", String.class);
                send.setAccessible(true);
                peer.getOutputStream().write(reply);
                expect("{\"result\":true}".equals(send.invoke(service, "{\"api\":\"Driver.pressHome\"}")),
                        "Home acknowledged after preview timeout");
                recovered.shutdownOutput();
                String sent = new String(peer.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
                expect(!sent.contains("stopCaptureScreen"), "never replay an uncertain command");
                int last = -1;
                for (String command : List.of("touchDown", "touchMove", "touchUp", "Driver.pressHome")) {
                    int at = sent.indexOf(command);
                    expect(at > last && at == sent.lastIndexOf(command), "one ordered " + command);
                    last = at;
                }
                // A broken write is also ambiguous. Only the next action
                // should be sent over the replacement socket.
                type.getMethod("onTouchDown", int.class, int.class).invoke(device, 1, 2);
                try (var next = (Socket) control.get(service); var lastPeer = server.accept()) {
                    lastPeer.setSoTimeout(1500);
                    expect(recovered.isClosed() && next != recovered, "replace a broken socket");
                    lastPeer.getOutputStream().write(reply);
                    expect("{\"result\":true}".equals(send.invoke(service, "{\"api\":\"Driver.pressHome\"}")),
                            "Home acknowledged after broken write");
                    for (String action : List.of("Down", "Up")) {
                        lastPeer.getOutputStream().write(reply);
                        type.getMethod("onTouch" + action, int.class, int.class).invoke(device, 36, 48);
                    }
                    next.shutdownOutput();
                    String finalCommand = new String(lastPeer.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
                    expect(finalCommand.startsWith("{\"api\":\"Driver.pressHome\"}"), "do not replay failed touch");
                    int down = finalCommand.indexOf("touchDown"), up = finalCommand.indexOf("touchUp");
                    expect(down > 0 && up > down && down == finalCommand.lastIndexOf("touchDown") &&
                            up == finalCommand.lastIndexOf("touchUp"), "single tap after broken write");
                    loader.stopping();
                    type.getMethod("onTouchDown", int.class, int.class).invoke(device, 1, 2);
                    expect(next.isClosed() && control.get(service) == next, "no reconnect on teardown");
                }
            }
            return elapsed;
        } finally {
            ((java.util.Timer) field(device, "Q").get(device)).cancel();
        }
    }

    public static void main(String[] args) throws Exception {
        if (args.length == 1) {
            // The SDK logs stack traces for the deliberately broken sockets.
            // Keep assertions and real test failures visible to the build.
            var out = System.out;
            var err = System.err;
            long elapsed;
            try (var quiet = new java.io.PrintStream(java.io.OutputStream.nullOutputStream())) {
                System.setOut(quiet);
                System.setErr(quiet);
                elapsed = checkLoader(Path.of(args[0]), true);
            } finally {
                System.setOut(out);
                System.setErr(err);
            }
            System.out.println("Pinned SDK shared session verified offline, preview timeout recovered in " +
                    elapsed + " ms, touch, Home and shutdown passed");
            return;
        }
        Path root = Path.of("target").toAbsolutePath().normalize();
        Files.createDirectories(root);
        Path temp = Files.createTempDirectory(root, "mirror-sdk-test.");
        try {
            Path jar = fakeSdk(temp);
            checkLoader(jar, false);
            Path hdc = temp.resolve("hdc");
            Files.writeString(hdc, "fixture");
            if (!hdc.toFile().setExecutable(true)) throw new IOException("test connector is not executable");
            String open = "{\"op\":\"open\",\"serial\":\"TEST12345\",\"hdc\":\"" + hdc + "\"}\n";
            String commands = open
                    + "{\"op\":\"down\",\"x\":12,\"y\":34}\n"
                    + "{\"op\":\"move\",\"x\":13,\"y\":35}\n"
                    + "{\"op\":\"up\",\"x\":14,\"y\":36}\n"
                    + "{\"op\":\"keyframe\"}\n"
                    + "{\"op\":\"horizontal\"}\n"
                    + "{\"op\":\"vertical\"}\n"
                    + "{\"op\":\"close\"}\n";
            System.clearProperty("mirror.test.log");
            List<Record> success = run(commands, jar);
            expect(success.size() == 2, "ready and AVC records");
            expect(success.get(0).type == 2 && success.get(0).payload.length == 0,
                    "ready record framing");
            expect(success.get(1).type == 1 && java.util.Arrays.equals(success.get(1).payload,
                    new byte[]{0, 0, 0, 1, 0x67}), "AVC record framing");
            String log = System.getProperty("mirror.test.log", "");
            expect(log.contains("scale:1;") && log.contains("start;") && log.contains("down:12,34;") &&
                    log.contains("move:13,35;") && log.contains("up:14,36;") &&
                    log.contains("keyframe;") && log.contains("horizontal;") &&
                    log.contains("vertical;") && log.contains("stop;"), "device API calls");
            List<Record> delayed = run(open.replace("TEST12345", "EMPTY12345"), jar);
            expect(delayed.size() == 2 && delayed.get(0).type == 2 && delayed.get(1).type == 1,
                    "an empty startup payload must not end video or count as a frame");
            System.clearProperty("mirror.test.log");
            run(open.replace("}\n", ",\"scale\":3}\n"), jar);
            expect(System.getProperty("mirror.test.log", "").contains("scale:3;"),
                    "explicit video scale");
            expect(error(run(open.replace("}\n", ",\"scale\":0}\n"), jar)),
                    "video scale lower bound");
            expect(error(run(open.replace("}\n", ",\"scale\":9}\n"), jar)),
                    "video scale upper bound");
            expect(error(run(open.replace("}\n", ",\"scale\":\"2\"}\n"), jar)),
                    "video scale integer type");
            String imageOpen = open.replace("}\n", ",\"preview\":1}\n");
            System.clearProperty("mirror.test.log");
            List<Record> images = run(imageOpen + "{\"op\":\"close\"}\n", jar);
            expect(images.size() == 5 && images.get(0).type == 4 && images.get(1).type == 4 &&
                    images.get(2).type == 4 && images.get(3).type == 2 && images.get(4).type == 1,
                    "three JPEG previews precede ready and video");
            for (int i = 0; i < 3; i++) expect(images.get(i).payload.length == 6 &&
                    images.get(i).payload[0] == (byte) 0xff && images.get(i).payload[3] == i + 1 &&
                    images.get(i).payload[5] == (byte) 0xd9,
                    "complete JPEG preview framing");
            String imageLog = System.getProperty("mirror.test.log", "");
            expect(imageLog.contains("imageScale:0.35;previewStart;start;") &&
                    imageLog.contains("previewStop;stop;"), "preview starts and stops in order");
            expect(!log.contains("previewStart;") && !log.contains("previewStop;"),
                    "default open does not start preview");
            expect(error(run(open.replace("}\n", ",\"preview\":2}\n"), jar)),
                    "preview mode range");
            expect(error(run(open.replace("}\n", ",\"preview\":-1}\n"), jar)),
                    "negative preview mode rejected");
            expect(error(run(open.replace("}\n", ",\"preview\":true}\n"), jar)),
                    "preview boolean rejected");
            expect(error(run(open.replace("}\n", ",\"preview\":\"1\"}\n"), jar)),
                    "preview string rejected");
            expect(run(open.replace("}\n", ",\"preview\":0}\n"), jar).size() == 2,
                    "explicitly disabled preview");
            expect(run(imageOpen.replace("TEST12345", "PREVIEWERROR12345"), jar).size() == 3,
                    "preview callback error leaves video running");
            expect(run(imageOpen.replace("TEST12345", "PREVIEWTHROW12345"), jar).size() == 2,
                    "preview start failure leaves video running");
            String live = open.replace("\"open\"", "\"images\"");
            for (String op : List.of("home", "back", "upgrade", "retire")) {
                expect(error(run(live + "{\"op\":\"" + op + "\"}\n", jar)),
                        "unrecognized SDK rejects shared operation " + op);
            }
            System.clearProperty("mirror.test.log");
            List<Record> early = run(live + "{\"op\":\"down\",\"x\":22,\"y\":43}\n", jar);
            expect(early.size() == 4 && early.stream().allMatch(packet -> packet.type == 5),
                    "interactive JPEG path is independent of the three still previews");
            String earlyLog = System.getProperty("mirror.test.log");
            expect(earlyLog.contains("imageScale:0.5;previewStart;down:22,43;up:22,43;previewStop;") &&
                    !earlyLog.contains(";start;") && !earlyLog.contains(";stop;"), "live images have their own controls and cleanup");
            Path withoutImageApi = fakeSdk(temp.resolve("no-image-api"), false);
            expect(error(run(live, withoutImageApi)), "image-only mode fails closed without its API");
            expect(run(imageOpen, withoutImageApi).size() == 2,
                    "missing image capture API leaves video running");
            expect(error(run("{\"op\":\"move\",\"x\":1,\"y\":1}\n", jar)),
                    "first command validation");
            expect(error(run(open + "{\"op\":\"down\",\"x\":-1,\"y\":1}\n", jar)),
                    "coordinate validation");
            expect(error(run(open + "{\"op\":\"down\",\"x\":1,\"x\":2,\"y\":1}\n", jar)),
                    "duplicate JSON field validation");
            expect(error(run("{\"op\":\"open\",\"serial\":\"TEST12345\",\"hdc\":\"/missing\"}\n", jar)),
                    "connector validation");
            expect(error(run("{\"op\":\"close\"}\n", jar)), "first close validation");
            expect(error(run(" ".repeat(4097) + "\n", jar)), "bounded command input");
            System.clearProperty("mirror.test.log");
            run(open, jar);
            expect(System.getProperty("mirror.test.log", "").contains("stop;"),
                    "end of input stops the SDK");
            String errorOpen = open.replace("TEST12345", "ERROR12345");
            expect(error(run(errorOpen, jar)), "SDK callback error record");
            String stopError = open.replace("TEST12345", "STOPERROR12345");
            expect(run(stopError + "{\"op\":\"close\"}\n", jar).size() == 2,
                    "stop failure and late callback cannot corrupt records");
            System.clearProperty("mirror.test.log");
            run(open + "{\"op\":\"down\",\"x\":21,\"y\":42}\n" +
                    "{\"op\":\"move\",\"x\":22,\"y\":43}\n" +
                    "{\"op\":\"close\"}\n", jar);
            String released = System.getProperty("mirror.test.log", "");
            expect(released.contains("up:22,43;stop;"), "held contact released before stopping capture");
            Process process = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                    "-Dscreenmoor.sdk.jar=" + jar, "-cp", System.getProperty("java.class.path"),
                    "screenmoor.sdk.ScreenMoorSDK", "--mirror-sdk").start();
            try (var stdin = process.getOutputStream()) {
                stdin.write(open.replace("TEST12345", "NOISY12345").getBytes(java.nio.charset.StandardCharsets.UTF_8));
            }
            expect(process.waitFor(5, TimeUnit.SECONDS), "SDK process exits after input closes");
            expect(process.exitValue() == 0, "SDK process exit status");
            expect(java.util.Arrays.equals(process.getInputStream().readAllBytes(),
                    new byte[]{2, 0, 0, 0, 0, 1, 0, 0, 0, 5, 0, 0, 0, 1, 0x67}),
                    "vendor stdout cannot enter the binary protocol");
            expect(process.getErrorStream().readAllBytes().length == 0,
                    "vendor stderr is suppressed");
            // The SDK may still be negotiating when the user closes the
            // preview. The bridge cannot read a close command in this case.
            Path stopped = temp.resolve("stopped");
            Process blocked = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                    "-Dscreenmoor.sdk.jar=" + jar, "-Dmirror.test.stop=" + stopped,
                    "-cp", System.getProperty("java.class.path"), "screenmoor.sdk.ScreenMoorSDK", "--mirror-sdk").start();
            try {
                blocked.getOutputStream().write(imageOpen.replace("TEST12345", "BLOCK12345")
                        .getBytes(java.nio.charset.StandardCharsets.UTF_8));
                blocked.getOutputStream().flush();
                long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
                while (blocked.isAlive() && blocked.getInputStream().available() < 33 && System.nanoTime() < deadline)
                    Thread.sleep(10);
                expect(blocked.getInputStream().available() >= 33, "preview delivered during blocking open");
                blocked.destroy();
                expect(blocked.waitFor(5, TimeUnit.SECONDS) && Files.readString(stopped).equals("both"),
                        "termination during startup releases both capture paths");
            } finally {
                if (blocked.isAlive()) blocked.destroyForcibly().waitFor();
            }
            System.out.println("ScreenMoorSDK protocol tests passed");
        } finally {
            try (var entries = Files.walk(temp)) {
                for (Path file : entries.sorted(Comparator.reverseOrder()).toList()) Files.delete(file);
            }
        }
    }

    private static boolean error(List<Record> records) {
        return !records.isEmpty() && records.get(records.size() - 1).type == 3 &&
                records.get(records.size() - 1).payload.length == 0;
    }

    private static List<Record> run(String commands, Path jar) throws Exception {
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        ScreenMoorSDK.run(new ByteArrayInputStream(commands.getBytes(java.nio.charset.StandardCharsets.UTF_8)),
                output, jar);
        List<Record> records = new ArrayList<>();
        try (DataInputStream data = new DataInputStream(new ByteArrayInputStream(output.toByteArray()))) {
            while (data.available() > 0) {
                int type = data.readUnsignedByte();
                int length = data.readInt();
                expect(length >= 0 && length <= 8 * 1024 * 1024, "record size");
                byte[] payload = data.readNBytes(length);
                expect(payload.length == length, "complete record");
                records.add(new Record(type, payload));
            }
        }
        return records;
    }

    private static void expect(boolean condition, String detail) {
        if (!condition) throw new AssertionError(detail);
    }

    private static Path fakeSdk(Path root) throws Exception { return fakeSdk(root, true); }

    private static Path fakeSdk(Path root, boolean imageApi) throws Exception {
        Path sources = root.resolve("api");
        Path compiled = root.resolve("classes");
        Files.createDirectories(sources);
        Files.createDirectories(compiled);
        Files.writeString(sources.resolve("HosRemoteConfig.java"), """
                package com.huawei.hosscrcpy.api;
                public class HosRemoteConfig {
                    public final String serial;
                    public HosRemoteConfig(String serial) { this.serial = serial; }
                    public void setHdcPath(String path) { }
                    public void setFrameRate(int value) { }
                    public void setBitRate(int value) { }
                    public void setIFrameInterval(int value) { }
                    public void setScale(int value) {
                        System.setProperty("mirror.test.log", System.getProperty("mirror.test.log", "") + "scale:" + value + ";");
                    }
                    public void setImageScaleSize(float value) {
                        System.setProperty("mirror.test.log", System.getProperty("mirror.test.log", "") + "imageScale:" + value + ";");
                    }
                }
                """);
        Files.writeString(sources.resolve("ScreenCapCallback.java"), """
                package com.huawei.hosscrcpy.api;
                public interface ScreenCapCallback {
                    void onData(java.nio.ByteBuffer bytes);
                    void onReady();
                    void onException(Throwable error);
                }
                """);
        String deviceSource = """
                package com.huawei.hosscrcpy.api;
                public class HosRemoteDevice {
                    private final HosRemoteConfig config;
                    private ScreenCapCallback callback;
                    private ScreenCapCallback imageCallback;
                    private static void log(String text) {
                        System.setProperty("mirror.test.log", System.getProperty("mirror.test.log", "") + text + ";");
                    }
                    public HosRemoteDevice(HosRemoteConfig config) { this.config = config; }
                    public void startImageScreenCapture(ScreenCapCallback callback) {
                        this.imageCallback = callback;
                        log("previewStart");
                        if (config.serial.startsWith("PREVIEWTHROW")) throw new IllegalStateException("preview unavailable");
                        callback.onData(java.nio.ByteBuffer.wrap("header of exactly thirty six bytes!!".getBytes()));
                        callback.onData(java.nio.ByteBuffer.wrap(new byte[]{(byte) 0xff, (byte) 0xd8, (byte) 0xff, 1, (byte) 0xff, (byte) 0xd9, 0}));
                        if (config.serial.startsWith("PREVIEWERROR")) {
                            callback.onException(new Exception("preview failed"));
                            return;
                        }
                        callback.onData(java.nio.ByteBuffer.wrap(new byte[]{(byte) 0xff, (byte) 0xd8, (byte) 0xff, 2}));
                        for (int i = 2; i <= 4; i++) callback.onData(java.nio.ByteBuffer.wrap(
                                new byte[]{(byte) 0xff, (byte) 0xd8, (byte) 0xff, (byte) i, (byte) 0xff, (byte) 0xd9}));
                    }
                    public void stopImageScreenCapture() { log("previewStop"); }
                    public void startCaptureScreen(ScreenCapCallback callback) {
                        this.callback = callback;
                        log("start");
                        if (config.serial.startsWith("BLOCK")) {
                            try { Thread.sleep(15000); } catch (InterruptedException ignored) { }
                        }
                        if (config.serial.startsWith("NOISY")) {
                            System.out.println("vendor stdout");
                            System.err.println("vendor stderr");
                        }
                        if (config.serial.startsWith("ERROR")) { callback.onException(new Exception()); return; }
                        callback.onReady();
                        if (config.serial.startsWith("EMPTY")) callback.onData(java.nio.ByteBuffer.allocate(0));
                        callback.onData(java.nio.ByteBuffer.wrap(new byte[]{0, 0, 0, 1, 0x67}));
                        if (imageCallback != null) imageCallback.onData(java.nio.ByteBuffer.wrap(
                                new byte[]{(byte) 0xff, (byte) 0xd8, (byte) 0xff, 9, (byte) 0xff, (byte) 0xd9}));
                    }
                    public void stopCaptureScreen() {
                        log("stop");
                        if (config.serial.startsWith("BLOCK") &&
                                System.getProperty("mirror.test.log", "").contains("previewStop;stop;")) {
                            try { java.nio.file.Files.writeString(java.nio.file.Path.of(
                                    System.getProperty("mirror.test.stop")), "both"); }
                            catch (java.io.IOException e) { throw new IllegalStateException(e); }
                        }
                        callback.onReady();
                        if (config.serial.startsWith("STOPERROR")) throw new IllegalStateException("stop failed");
                    }
                    public void onTouchDown(int x, int y) { log("down:" + x + "," + y); }
                    public void onTouchMove(int x, int y) { log("move:" + x + "," + y); }
                    public void onTouchUp(int x, int y) { log("up:" + x + "," + y); }
                    public void requestIDRFrame() { log("keyframe"); }
                    public void setRotationHorizontal() { log("horizontal"); }
                    public void setRotationVertical() { log("vertical"); }
                }
                """;
        if (!imageApi) {
            int first = deviceSource.indexOf("public void startImageScreenCapture");
            int after = deviceSource.indexOf("public void startCaptureScreen", first);
            expect(first >= 0 && after > first, "test fixture image API boundary");
            deviceSource = deviceSource.substring(0, first) + deviceSource.substring(after);
        }
        Files.writeString(sources.resolve("HosRemoteDevice.java"), deviceSource);
        var compiler = ToolProvider.getSystemJavaCompiler();
        if (compiler == null) throw new IOException("JDK compiler unavailable");
        int result = compiler.run(null, null, null, "-d", compiled.toString(),
                sources.resolve("HosRemoteConfig.java").toString(),
                sources.resolve("ScreenCapCallback.java").toString(),
                sources.resolve("HosRemoteDevice.java").toString());
        expect(result == 0, "SDK fixture compile");
        Path jar = root.resolve("sdk.jar");
        try (JarOutputStream output = new JarOutputStream(Files.newOutputStream(jar));
             var paths = Files.walk(compiled)) {
            for (Path file : paths.filter(Files::isRegularFile).toList()) {
                output.putNextEntry(new JarEntry(compiled.relativize(file).toString()));
                output.write(Files.readAllBytes(file));
                output.closeEntry();
            }
        }
        return jar;
    }
}
