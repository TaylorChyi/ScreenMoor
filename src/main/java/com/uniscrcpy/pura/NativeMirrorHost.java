package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcLocator;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.Consumer;
import java.util.function.Supplier;

/** Private pipe between the file workspace and its sibling AppKit executable.
 * The phone identity never travels on the command line, in a log, or over MCP. */
final class NativeMirrorHost {
    record Event(String event, String state, String backend, Long decoded, Long dropped,
                 List<String> paths, Boolean gallery, Long token, String choice, Boolean all) {
        boolean valid() {
            if (event == null) return false;
            return switch (event) {
                case "state" -> state != null && Set.of("connecting", "streaming", "locked", "protected",
                        "unknown", "failed", "no_video").contains(state);
                case "stats" -> decoded != null && dropped != null && decoded >= 0 && dropped >= 0 && backend != null && backend.matches("[a-zA-Z0-9+._-]{1,64}");
                case "drop" -> gallery != null && paths != null && !paths.isEmpty() && paths.size() <= 4096 &&
                        paths.stream().allMatch(p -> p != null && p.startsWith("/") && p.indexOf(0) < 0);
                case "choice" -> token != null && all != null && choice != null && (Set.of("skip", "keep", "stop").contains(choice)
                        || choice.startsWith("name:") && choice.length() <= 1024);
                default -> false;
            };
        }
    }

    static Path executable() {
        String launcher = System.getProperty("jpackage.app-path");
        if (launcher == null || "legacy".equals(System.getenv("SCREENMOOR_MIRROR_ENGINE"))) return null;
        var binary = Path.of(launcher).resolveSibling("ScreenMoorMirror");
        return Files.isExecutable(binary) ? binary : null;
    }

    private final BlockingQueue<String> commands = new ArrayBlockingQueue<>(32);
    private final CompletableFuture<Void> completion = new CompletableFuture<>();
    private volatile Process process;
    private volatile boolean closing;
    private static final String CLOSE = "{\"op\":\"close\"}";
    private final Supplier<Path> connector;
    private final Consumer<Runnable> dispatch;

    NativeMirrorHost() { this(HdcLocator::locate, Workspace::dispatch); }

    NativeMirrorHost(Supplier<Path> connector, Consumer<Runnable> dispatch) {
        this.connector = connector;
        this.dispatch = dispatch;
    }

    void start(Path binary, String serial, boolean automatic, boolean dark, boolean english, Consumer<Event> receive) {
        Thread.startVirtualThread(() -> {
            boolean failed = false;
            try {
                var config = Map.of("op", "open", "serial", serial, "hdc", connector.get().toString(),
                        "automatic", automatic, "dark", dark, "english", english);
                if (closing) return;
                var child = new ProcessBuilder(binary.toString(), "--session")
                        .redirectError(ProcessBuilder.Redirect.DISCARD).start();
                process = child;
                Thread.startVirtualThread(() -> write(child, config));
                try (var input = child.inputReader(StandardCharsets.UTF_8)) {
                    for (String line; (line = input.readLine()) != null;) {
                        if (closing) continue;
                        if (line.length() > 2_000_000) throw new IOException();
                        Event event = DesktopBridge.JSON.readValue(line, Event.class);
                        if (!event.valid()) throw new IOException();
                        dispatch.accept(() -> { if (!closing) receive.accept(event); });
                    }
                }
                if (!child.waitFor(4, TimeUnit.SECONDS) || child.exitValue() != 0) throw new IOException();
            } catch (Exception ignored) {
                failed = !closing;
            } finally {
                commands.clear();
                commands.offer(CLOSE);
                Process child = process;
                if (child != null && child.isAlive()) {
                    try {
                        child.destroy();
                        if (!child.waitFor(1, TimeUnit.SECONDS)) child.destroyForcibly().waitFor(2, TimeUnit.SECONDS);
                    } catch (InterruptedException interrupted) {
                        child.destroyForcibly();
                        Thread.currentThread().interrupt();
                    }
                }
                if (failed) completion.completeExceptionally(new IOException("AppKit mirror stopped unexpectedly"));
                else completion.complete(null);
            }
        });
    }

    private void write(Process child, Map<String,?> config) {
        try (var writer = child.outputWriter(StandardCharsets.UTF_8)) {
            writer.write(DesktopBridge.JSON.writeValueAsString(config));
            writer.newLine();
            writer.flush();
            while (true) {
                var next = commands.take();
                writer.write(next);
                writer.newLine();
                writer.flush();
                if (CLOSE.equals(next)) return;
            }
        } catch (IOException | InterruptedException ignored) {
            // EOF releases the capture process even when the host leaves unexpectedly.
        }
    }
    void send(Map<String,?> command) {
        if (!closing && !commands.offer(DesktopBridge.JSON.writeValueAsString(command))) close();
    }
    CompletableFuture<Void> stopped() { return completion; }
    void close() {
        if (closing) return;
        closing = true;
        commands.clear();
        commands.offer(CLOSE);
        CompletableFuture.delayedExecutor(12, TimeUnit.SECONDS).execute(() -> {
            var child = process;
            if (child != null && child.isAlive()) child.destroyForcibly();
        });
    }
}
