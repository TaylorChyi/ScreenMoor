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

    public static CallOptions idr(CallOptions options) {
        return options.withDeadlineAfter(400, TimeUnit.MILLISECONDS);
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
