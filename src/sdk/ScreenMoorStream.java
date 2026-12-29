package screenmoor.sdk;

import io.grpc.CallOptions;
import io.grpc.Channel;
import io.grpc.ClientCall;
import io.grpc.ConnectivityState;
import io.grpc.ManagedChannel;
import io.grpc.ManagedChannelRegistry;
import io.grpc.MethodDescriptor;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import io.grpc.stub.ClientCalls;
import java.io.EOFException;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.Iterator;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Loaded with the pinned SDK's own gRPC classes. The SDK sends onReady before
 * reading its iterator. Keep that callback (and thus IDR requests) live during
 * startup. Never put a deadline on a healthy, long-running video stream.
 */
public final class ScreenMoorStream<Q, R> implements Iterator<R> {
    private final ManagedChannel channel;
    private final MethodDescriptor<Q, R> method;
    private final CallOptions options;
    private final Q request;
    private final AtomicBoolean waiting = new AtomicBoolean(true);
    private final ClientCall<Q, R> first;
    private Iterator<R> packets;
    private boolean started;
    private static volatile boolean closing;

    private ScreenMoorStream(ManagedChannel channel, MethodDescriptor<Q, R> method, CallOptions options, Q request) {
        this.channel = channel;
        this.method = method;
        this.options = options.withWaitForReady();
        this.request = request;
        first = channel.newCall(method, this.options);
        packets = ClientCalls.blockingServerStreamingCall(first, request);
    }

    public static <Q, R> Iterator<R> open(Channel channel, MethodDescriptor<Q, R> method, CallOptions options, Q request) {
        if (!(channel instanceof ManagedChannel managed))
            return ClientCalls.blockingServerStreamingCall(channel, method, options, request);
        return new ScreenMoorStream<>(managed, method, options, request);
    }

    // This class is scoped to one isolated loader per bridge.
    public static void stop() { closing = true; }

    // Resolve transport providers while HDC starts the encoder. This does
    // not build a channel, dial a port or send a request.
    public static void prepare() {
        if (!closing) ManagedChannelRegistry.getDefaultRegistry();
    }

    // Only Swift's validated, session-private metadata is eligible. A miss
    // leaves the actual command and timeout on the original SDK path.
    public static String probe(String command) {
        String directory = System.getenv("SCREENMOOR_PORT_DIR");
        if (directory == null || System.getProperty("screenmoor.sdk.connector") == null) return null;
        return probe(Path.of(directory), command);
    }

    static String probe(Path directory, String command) {
        String name = switch (command) {
            case "file /system/bin/uitest" -> "tool";
            case "/system/bin/uitest --version" -> "version";
            case "cat /data/local/tmp/agent.so | grep -a UITEST_AGENT_LIBRARY" -> "agent";
            case null, default -> null;
        };
        if (name == null || closing || !directory.isAbsolute() ||
                !Files.isDirectory(directory, LinkOption.NOFOLLOW_LINKS)) return null;
        Path file = directory.resolve(name);
        if (!Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)) return null;
        try (var reader = Files.newInputStream(file, LinkOption.NOFOLLOW_LINKS)) {
            byte[] data = reader.readNBytes(514);
            if (data.length < 2 || data.length > 513 || data[data.length - 1] != '\n') return null;
            for (int i = 0; i < data.length - 1; i++) if (data[i] < 32 || data[i] > 126) return null;
            if (!Files.notExists(directory.resolve("images-ready"), LinkOption.NOFOLLOW_LINKS) ||
                    !Files.notExists(directory.resolve("changed"), LinkOption.NOFOLLOW_LINKS)) return null;
            return new String(data, 0, data.length - 1, StandardCharsets.US_ASCII);
        } catch (IOException unavailable) {
            return null;
        }
    }

    public static CallOptions idr(CallOptions options) {
        return options.withDeadlineAfter(400, TimeUnit.MILLISECONDS);
    }

    // The command has already been written. Never resend an ambiguous
    // gesture or leave a late reply to be consumed by the next command.
    public static String controlReply(Socket socket, byte[] buffer) throws IOException {
        socket.setSoTimeout(400);
        int count = socket.getInputStream().read(buffer);
        if (count <= 0) throw new EOFException("Control channel closed");
        return new String(buffer, 0, count, StandardCharsets.UTF_8);
    }

    // Called only from the SDK's IOException handler on the command thread.
    // This replaces just the control socket, leaving the encoder and all
    // forwarding rules alone. No target or port comes from the command pipe.
    public static Socket restoreControl(Socket previous) {
        var address = previous.getRemoteSocketAddress();
        try { previous.close(); } catch (IOException ignored) { }
        if (closing) return previous; // Never re-open a socket during teardown.
        if (!(address instanceof InetSocketAddress peer) || peer.isUnresolved() ||
                !peer.getAddress().isLoopbackAddress()) return null;
        Socket next = new Socket();
        try {
            next.connect(peer, 200);
            next.setTcpNoDelay(true);
            if (!closing) return next;
        } catch (IOException unavailable) {
            // Let the SDK re-establish its own forwards if the port went away.
        }
        try { next.close(); } catch (IOException ignored) { }
        return closing ? previous : null;
    }

    private boolean live() { return !closing && !channel.isShutdown(); }

    private void watch() {
        try {
            // The phone can publish its forwarding rule before the encoder
            // listens. Nudge only failed connections, never a ready channel.
            for (int delay : new int[]{100, 250, 450, 700}) {
                Thread.sleep(delay);
                if (!waiting.get() || !live()) return;
                if (channel.getState(false) == ConnectivityState.TRANSIENT_FAILURE)
                    channel.resetConnectBackoff();
            }
            if (waiting.compareAndSet(true, false)) first.cancel("No initial video packet", null);
        } catch (InterruptedException done) {
            Thread.currentThread().interrupt();
        }
    }

    @Override public boolean hasNext() {
        if (started) return packets.hasNext();
        started = true;
        Thread timer = Thread.ofPlatform().daemon().name("screenmoor-first-packet").start(this::watch);
        boolean arrived;
        try {
            arrived = packets.hasNext();
        } catch (StatusRuntimeException error) {
            // Only our startup timeout can reissue a subscription. Never
            // retry EOF, a server error, a normal cancellation or shutdown.
            if (error.getStatus().getCode() != Status.Code.CANCELLED || waiting.get() || !live()) throw error;
            arrived = false;
        } finally {
            timer.interrupt();
        }
        if (waiting.getAndSet(false) || !live()) return arrived;
        // Cancellation won the race with the first packet. Discard that
        // iterator and get a fresh stream on the same channel exactly once.
        packets = ClientCalls.blockingServerStreamingCall(channel, method, options, request);
        return packets.hasNext();
    }

    @Override public R next() {
        if (!started) hasNext();
        return packets.next();
    }
}
