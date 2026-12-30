package screenmoor.sdk;

import io.grpc.CallOptions;
import io.grpc.ClientCall;
import io.grpc.ConnectivityState;
import io.grpc.ManagedChannel;
import io.grpc.Metadata;
import io.grpc.MethodDescriptor;
import io.grpc.Status;
import io.grpc.StatusRuntimeException;
import java.nio.file.Files;
import java.util.Iterator;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/** Runs with the pinned gRPC library and an in-memory channel. No device, network or media. */
public final class ScreenMoorStreamTest {
    private enum Scenario { LIVE, CONNECTING, SILENT, ERROR, EOF, CANCELLED, STOP }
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
            if (scenario == Scenario.CONNECTING) return ConnectivityState.CONNECTING;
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
                    if (scenario == Scenario.CONNECTING && number == 1) {
                        // Transport takes longer than the old fixed cancellation
                        // deadline. Its pending call must still receive the IDR.
                        Thread.ofPlatform().daemon().start(() -> {
                            try { Thread.sleep(1750); }
                            catch (InterruptedException e) { Thread.currentThread().interrupt(); return; }
                            if (cancellations.get() == 0) {
                                listener.onMessage((R)token);
                                listener.onClose(Status.OK, new Metadata());
                            }
                        });
                        return;
                    }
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
                check(scenario == Scenario.LIVE || scenario == Scenario.SILENT || scenario == Scenario.CONNECTING);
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

    private static void checkProbes() throws Exception {
        var dir = Files.createTempDirectory("screenmoor-probes");
        var version = dir.resolve("version");
        var tool = dir.resolve("tool");
        String query = "/system/bin/uitest --version";
        try {
            check(ScreenMoorStream.probe(dir, query) == null);
            Files.writeString(version, "7.0.0.1\n");
            check("7.0.0.1".equals(ScreenMoorStream.probe(dir, query)));
            check(ScreenMoorStream.probe(dir, "pidof uitest") == null);
            check(ScreenMoorStream.probe(dir, query + " ") == null);
            Files.createSymbolicLink(tool, version);
            check(ScreenMoorStream.probe(dir, "file /system/bin/uitest") == null);
            for (String marker : new String[]{"changed", "images-ready"}) {
                var path = Files.createFile(dir.resolve(marker));
                try { check(ScreenMoorStream.probe(dir, query) == null); }
                finally { Files.delete(path); }
            }
            for (String malformed : new String[]{"", "\n", "partial", "a\nb\n", "a".repeat(513) + "\n"}) {
                Files.writeString(version, malformed);
                check(ScreenMoorStream.probe(dir, query) == null);
            }
        } finally {
            Files.deleteIfExists(tool);
            Files.deleteIfExists(version);
            Files.delete(dir);
        }
    }

    public static void main(String[] args) throws Exception {
        checkProbes();
        var options = ScreenMoorStream.idr(CallOptions.DEFAULT);
        check(options.isWaitForReady());
        var deadline = options.getDeadline();
        check(deadline != null && deadline.timeRemaining(TimeUnit.MILLISECONDS) <= 400);
        for (Scenario scenario : Scenario.values()) run(scenario);
        System.out.println("Stream startup, stalled first packet, cancellation and IDR deadline passed");
    }
}
