package com.uniscrcpy.pura;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import com.uniscrcpy.util.Platform;
import java.nio.file.*;
import java.util.Map;
import java.util.concurrent.*;
import static org.junit.jupiter.api.Assertions.*;

final class NativeMirrorHostTest {
    /** The packaged desktop must serve commands without a JavaFX application or a real phone. */
    @Test @EnabledOnOs(OS.MAC)
    void desktopRecoversOnceAndHonoursStop(@TempDir Path root) throws Exception {
        var resources = Files.createDirectories(root.resolve("hdc").resolve(Platform.platformDir()));
        Files.writeString(resources.resolve(Platform.libusbLibraryName()), "test");
        Files.writeString(resources.resolve("hdc"), """
                #!/bin/sh
                case "$1" in
                  -v) echo fixture ;;
                  list) echo 'DEMO12345 USB Connected' ;;
                  -t) printf 'SM1\\nHUAWEI\\nphone\\nDemo\\nModel\\n1\\nSM2\\n' ;;
                  *) exit 2 ;;
                esac
                """);
        var binary = Files.writeString(root.resolve("ScreenMoorMirror"), """
                #!/bin/sh
                cd "$(dirname "$0")"
                IFS= read -r config || exit 1
                echo start >> events
                if [ ! -f retry ]; then touch retry; exit 2; fi
                echo '{"event":"state","state":"protected"}'
                echo '{"event":"stats","backend":"hardware","decoded":1,"dropped":0}'
                echo '{"event":"state","state":"streaming"}'
                while IFS= read -r message; do
                  case "$message" in *close*) echo stop >> events; exit 0 ;; esac
                done
                """);
        assertTrue(binary.toFile().setExecutable(true, true));
        var log = root.resolve("desktop.log");
        var command = new ProcessBuilder(Path.of(System.getProperty("java.home"), "bin/java").toString(),
                "-Duser.home=" + root, "-Djpackage.app-path=" + root.resolve("ScreenMoorCore"),
                "-Djava.awt.headless=true", "-Dglass.platform=NoWindow", "-cp",
                root + ":" + System.getProperty("surefire.test.class.path", System.getProperty("java.class.path")),
                PuraLink.class.getName(), "--desktop");
        command.environment().remove("SCREENMOOR_MIRROR_ENGINE");
        var process = command.redirectErrorStream(true).redirectOutput(log.toFile()).start();
        try {
            awaitState(process, log, "streaming");
            assertTrue(Files.readString(log).contains("\"mirror\":\"protected\""));
            var pipe = process.outputWriter();
            pipe.write("{\"op\":\"stop\",\"session\":1,\"id\":7}\n");
            pipe.flush();
            awaitState(process, log, "idle");
            assertTrue(Files.readString(log).contains("\"mirror\":\"stopping\""));
            pipe.close();
            assertTrue(process.waitFor(8, TimeUnit.SECONDS));
            assertEquals(0, process.exitValue());
            assertEquals("start\nstart\nstop\n", Files.readString(root.resolve("events")));
        } finally {
            if (process.isAlive()) process.destroyForcibly().waitFor(3, TimeUnit.SECONDS);
        }
    }

    private static void awaitState(Process process, Path log, String state) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(16);
        do {
            String last = Files.readAllLines(log).stream().filter(s -> s.startsWith("SM ") && s.contains("\"mirror\":"))
                    .reduce("", (a, b) -> b);
            if (last.contains("\"mirror\":\"" + state + "\"")) return;
            Thread.sleep(50);
        } while (process.isAlive() && System.nanoTime() < deadline);
        fail("missing state " + state + " in " + Files.readString(log));
    }

    @Test void launchesSiblingAndClosesOnBothEnds(@TempDir Path root) throws Exception {
        var helper = Files.writeString(root.resolve("ScreenMoorMirror"), """
                #!/bin/sh
                [ "$1" = "--session" ] || exit 1
                cd "$(dirname "$0")"
                IFS= read -r config || exit 2
                echo "$config" > config
                echo '{"event":"state","state":"locked"}'
                IFS= read -r cmd || exit 3
                echo "$cmd" > command
                echo '{"event":"stats","backend":"videotoolbox-hardware","decoded":3,"dropped":0}'
                IFS= read -r last || exit 4
                echo "$last" > last
                """);
        assertTrue(helper.toFile().setExecutable(true, true));
        var child = new NativeMirrorHost(() -> root.resolve("hdc"), Runnable::run);
        var events = new ArrayBlockingQueue<NativeMirrorHost.Event>(2);
        child.start(helper, "DEMO12345", true, false, true, events::add);
        try {
            assertEquals("locked", events.poll(5, TimeUnit.SECONDS).state());
            child.send(Map.of("op", "theme", "dark", true));
            assertEquals(3L, events.poll(5, TimeUnit.SECONDS).decoded());
        } finally {
            child.close();
            child.close();
            child.stopped().get(5, TimeUnit.SECONDS);
        }
        assertEquals(Map.of("op","open","serial","DEMO12345","hdc",root.resolve("hdc").toString(),
                "automatic",true,"dark",false,"english",true), read(root, "config"));
        assertEquals(Map.of("op","theme","dark",true), read(root, "command"));
        assertEquals(Map.of("op","close"), read(root, "last"));
    }

    @Test void invalidChildOutputEndsTheAttempt(@TempDir Path root) throws Exception {
        var helper = Files.writeString(root.resolve("ScreenMoorMirror"), """
                #!/bin/sh
                read -r line || exit 1
                echo '{"event":"state","state":"invalid"}'
                read -r line
                """);
        assertTrue(helper.toFile().setExecutable(true, true));
        var child = new NativeMirrorHost(() -> root.resolve("hdc"), Runnable::run);
        child.start(helper, "DEMO12345", true, false, false, e -> fail("unexpected event"));
        assertThrows(ExecutionException.class, () -> child.stopped().get(5, TimeUnit.SECONDS));
    }

    private static Map<?,?> read(Path root, String file) throws Exception {
        return DesktopBridge.JSON.readValue(Files.readString(root.resolve(file)), Map.class);
    }

    @Test void onlyKnownEventsEnterTheWorkspace() {
        assertTrue(accepted("""
                {"event":"state","state":"protected"}"""));
        assertTrue(accepted("""
                {"event":"stats","backend":"videotoolbox-hardware","decoded":1,"dropped":0}"""));
        assertTrue(accepted("""
                {"event":"drop","paths":["/tmp/example"],"gallery":false}"""));
        assertTrue(accepted("""
                {"event":"choice","token":27,"choice":"name:example","all":false}"""));
        assertFalse(accepted("""
                {"event":"drop","paths":["relative"]}"""));
        assertFalse(accepted("""
                {"event":"choice","token":27,"choice":"replace"}"""));
        assertFalse(accepted("""
                {"event":"stats","backend":"bad value","decoded":1}"""));
        assertFalse(accepted("""
                {"event":"state","state":"unexpected"}"""));
    }

    @Test void sdkProtocolWithSyntheticDevice() throws Exception {
        com.uniscrcpy.adapter.harmony.MirrorSdkTest.main(new String[0]);
    }

    private static boolean accepted(String json) {
        return DesktopBridge.JSON.readValue(json, NativeMirrorHost.Event.class).valid();
    }
}
