package com.uniscrcpy.adapter.harmony;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.*;

class ComponentCacheTest {
    @TempDir Path temporary;

    private static ComponentCache.Part part(String name, String contents, boolean executable) {
        byte[] bytes = contents.getBytes(StandardCharsets.UTF_8);
        return new ComponentCache.Part(name, () -> new ByteArrayInputStream(bytes), executable);
    }

    @Test
    void installsVersionedPairAndRepairsCorruptionWithoutChangingOldVersion() throws Exception {
        Path home = temporary.resolve("home");
        var first = List.of(part("hdc", "first", true), part("libusb_shared.dylib", "library", false));
        Path hdc = ComponentCache.install(home, "hdc-mac-arm64", first, "hdc");
        assertEquals("first", Files.readString(hdc));
        assertEquals("library", Files.readString(hdc.resolveSibling("libusb_shared.dylib")));
        assertTrue(Files.isExecutable(hdc));
        assertEquals(hdc, ComponentCache.install(home, "hdc-mac-arm64", first, "hdc"));

        Path updated = ComponentCache.install(home, "hdc-mac-arm64",
                List.of(part("hdc", "second", true), first.get(1)), "hdc");
        assertNotEquals(hdc, updated);
        assertEquals("first", Files.readString(hdc));
        ComponentCache.release(updated);
        Files.writeString(updated, "broken");
        assertEquals(updated, ComponentCache.install(home, "hdc-mac-arm64",
                List.of(part("hdc", "second", true), first.get(1)), "hdc"));
        assertEquals("second", Files.readString(updated));
        assertEquals("first", Files.readString(hdc));
    }

    @Test
    void rejectsMissingAndSymlinkedComponents() throws Exception {
        Path home = temporary.resolve("home");
        assertThrows(IOException.class, () -> ComponentCache.install(home, "hos-scrcpy",
                List.of(new ComponentCache.Part("jar", () -> null, false)), "jar"));
        Path original = ComponentCache.install(home, "hos-scrcpy",
                List.of(part("jar", "contents", false)), "jar");
        Files.delete(original);
        Files.createSymbolicLink(original, temporary.resolve("outside"));
        assertThrows(IOException.class, () -> ComponentCache.install(home, "hos-scrcpy",
                List.of(part("jar", "contents", false)), "jar"));
    }

    @Test
    void serialisesConcurrentInstallersInOneProcess() throws Exception {
        Path home = temporary.resolve("home");
        var parts = List.of(part("hdc", "binary", true), part("libusb", "library", false));
        try (var workers = Executors.newFixedThreadPool(4)) {
            var jobs = java.util.stream.IntStream.range(0, 12).mapToObj(i -> workers.submit(
                    () -> ComponentCache.install(home, "hdc-mac-arm64", parts, "hdc"))).toList();
            for (var job : jobs) assertEquals(jobs.getFirst().get(10, TimeUnit.SECONDS),
                    job.get(10, TimeUnit.SECONDS));
        }
    }

    @Test
    void recoversInterruptedOwnedStageAndPrunesIdleVersions() throws Exception {
        Path home = temporary.resolve("home");
        var first = List.of(part("hdc", "version-one", true));
        Path one = ComponentCache.install(home, "hdc-mac-arm64", first, "hdc");
        ComponentCache.release(one);
        Path stage = one.getParent().resolveSibling(".install-" + one.getParent().getFileName());
        Files.createDirectory(stage);
        Files.copy(one.getParent().resolve(".screenmoor-component-v1"),
                stage.resolve(".screenmoor-component-v1"));
        Files.writeString(stage.resolve("hdc"), "partial");
        assertEquals(one, ComponentCache.install(home, "hdc-mac-arm64", first, "hdc"));
        assertFalse(Files.exists(stage));
        ComponentCache.release(one);

        Path oldStage = one.getParent().resolveSibling(".install-" + "a".repeat(64));
        Files.createDirectory(oldStage);
        Files.copy(one.getParent().resolve(".screenmoor-component-v1"),
                oldStage.resolve(".screenmoor-component-v1"));
        Files.writeString(oldStage.resolve("hdc"), "partial");

        Path two = ComponentCache.install(home, "hdc-mac-arm64",
                List.of(part("hdc", "version-two", true)), "hdc");
        assertFalse(Files.exists(oldStage));
        ComponentCache.release(two);
        Path unknownStage = one.getParent().resolveSibling(".install-" + "b".repeat(64));
        Files.createDirectory(unknownStage);
        Files.copy(two.getParent().resolve(".screenmoor-component-v1"),
                unknownStage.resolve(".screenmoor-component-v1"));
        Files.writeString(unknownStage.resolve("notes.txt"), "unrelated");
        Path three = ComponentCache.install(home, "hdc-mac-arm64",
                List.of(part("hdc", "version-three", true)), "hdc");
        assertEquals("version-three", Files.readString(three));
        assertFalse(Files.exists(one));
        assertTrue(Files.exists(two));
        assertEquals("unrelated", Files.readString(unknownStage.resolve("notes.txt")));
    }
}
