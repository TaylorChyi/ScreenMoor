package screenmoor.sdk;

import io.grpc.CallOptions;
import io.grpc.ClientCall;
import io.grpc.ConnectivityState;
import io.grpc.ManagedChannel;
import io.grpc.Metadata;
import io.grpc.MethodDescriptor;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import java.util.Iterator;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** Runs with the pinned gRPC library and an in-memory channel. No device, network or media. */
public final class ScreenMoorStreamTest {
    private enum Scenario { LIVE, SILENT, ERROR, EOF, CANCELLED, STOP }
    private static final class Fixture extends ManagedChannel {
        final Scenario scenario;
        final AtomicInteger calls = new AtomicInteger();
        final AtomicInteger cancellations = new AtomicInteger();
        final AtomicInteger resets = new AtomicInteger();
        boolean shutdown;

        Fixture(Scenario scenario) { this.scenario = scenario; }
        public ManagedChannel shutdown() { shutdown = true; return this; }
        public ManagedChannel shutdownNow() { return shutdown(); }
        public boolean isShutdown() { return shutdown; }
        public boolean isTerminated() { return shutdown; }
        public boolean awaitTermination(long t, TimeUnit unit) { return shutdown; }
        public String authority() { return "test"; }
        public ConnectivityState getState(boolean request) {
            return resets.get() == 0 ? ConnectivityState.TRANSIENT_FAILURE : ConnectivityState.READY;
        }
        public void resetConnectBackoff() { resets.incrementAndGet(); }
        public <Q,R> ClientCall<Q,R> newCall(MethodDescriptor<Q,R> method, CallOptions options) {
            check(options.isWaitForReady() && options.getDeadline() == null);
            int number = calls.incrementAndGet();
            return new ClientCall<>() {
                Listener<R> listener;
                Q token;
                public void start(Listener<R> value, Metadata metadata) { listener = value; }
                public void sendMessage(Q value) { token = value; }
                public void request(int count) { }
                public void cancel(String reason, Throwable cause) {
                    cancellations.incrementAndGet();
                    listener.onClose(Status.CANCELLED, new Metadata());
                }
                @SuppressWarnings("unchecked")
                public void halfClose() {
                    if (scenario == Scenario.SILENT && number == 1) return;
                    if (scenario == Scenario.STOP) ScreenMoorStream.stop();
                    Status status = switch (scenario) {
                        case ERROR -> Status.UNAVAILABLE;
                        case CANCELLED, STOP -> Status.CANCELLED;
                        default -> Status.OK;
                    };
                    if (status.isOk() && scenario != Scenario.EOF) listener.onMessage((R)token);
                    listener.onClose(status, new Metadata());
                }
            };
        }
    }

    private static void check(boolean condition) {
        if (!condition) throw new AssertionError("Unexpected video startup sequence");
    }

    private static void run(Scenario scenario) {
        Fixture channel = new Fixture(scenario);
        // The fixture has no marshaller and never serializes the request.
        Iterator<String> packets = ScreenMoorStream.open(channel, null, CallOptions.DEFAULT, "packet");
        try {
            if (scenario == Scenario.EOF) check(!packets.hasNext());
            else {
                check(packets.hasNext() && packets.next().equals("packet") && !packets.hasNext());
                check(scenario == Scenario.LIVE || scenario == Scenario.SILENT);
            }
        } catch (StatusRuntimeException e) {
            check(e.getStatus().getCode() == (scenario == Scenario.ERROR ? Status.Code.UNAVAILABLE :
                    Status.Code.CANCELLED) && (scenario == Scenario.ERROR || scenario == Scenario.CANCELLED ||
                    scenario == Scenario.STOP));
        }
        int retries = scenario == Scenario.SILENT ? 1 : 0;
        check(channel.calls.get() == 1 + retries && channel.cancellations.get() == retries);
        check(channel.resets.get() == retries);
    }

    public static void main(String[] args) {
        var deadline = ScreenMoorStream.idr(CallOptions.DEFAULT).getDeadline();
        check(deadline != null && deadline.timeRemaining(TimeUnit.MILLISECONDS) <= 400);
        for (Scenario scenario : Scenario.values()) run(scenario);
        System.out.println("Stream startup, stalled first packet, cancellation and IDR deadline passed");
    }
}
