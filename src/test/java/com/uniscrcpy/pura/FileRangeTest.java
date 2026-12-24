package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import com.uniscrcpy.adapter.harmony.PhoneFiles;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class FileRangeTest {
    @TempDir Path tmp;
    static final String VERSION = "5368709120|42|mtime|ctime";

    @Test void rejectsInvalidOrOverflowingRangesBeforeUsb() throws IOException {
        var files = new PhoneFiles(new HdcClient(tmp.resolve("missing")), "demo");
        var target = tmp.resolve("block");
        String remote = PhoneFiles.ROOT + "/clip.mp4";
        for (long offset : new long[]{-1, Long.MAX_VALUE, 5368709119L}) {
            assertThrows(IOException.class, () -> files.readRange(remote, VERSION, offset, 2, target));
        }
        for (int count : new int[]{-1, 0, 2097153}) {
            assertThrows(IOException.class, () -> files.readRange(remote, VERSION, 0, count, target));
        }
        assertThrows(IOException.class, () -> files.readRange(remote, "invalid", 0, 1, target));
        assertThrows(IOException.class, () -> files.readRange(PhoneFiles.ROOT + "/../x", VERSION, 0, 1, target));
        assertFalse(Files.exists(target));
    }

    @Test void readsBeyondFourGiBAndCleansBothSides() throws IOException {
        var docs = Files.createDirectories(tmp.resolve("Docs/Download"));
        Files.createFile(docs.resolve("a's.mp4"));
        Files.createSymbolicLink(docs.resolve("link.mp4"), docs.resolve("a's.mp4"));
        // Run the real parent/leaf guards. Substitute Toybox stat and dd on macOS.
        var hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                cd "$(dirname "$0")" || exit 1
                root=$PWD
                if [ "$3" = file ]; then
                    test "$4" = recv || exit 1
                    if [ -f short ]; then printf a > "$6"; else cp "$root/${5##*/}" "$6"; fi
                    exit
                fi
                cmd=$(printf '%s' "$4" | sed "s|/storage/media/100/local/files/Docs|$root/Docs|g;s|/data/local/tmp|$root|g")
                stat() {
                    case "$1:$2" in
                        -f:*) if [ -f "$root/full" ]; then echo '1 4096'; else echo '91939662 4096'; fi ;;
                        -c:%s) echo 4 ;;
                        *) echo '5368709120|42|mtime|ctime' ;;
                    esac
                }
                dd() {
                    case "$*" in
                        *"skip=4294967301 count=4 "*) printf 'A\\000BC' > "${2#of=}" ;;
                        *) return 1 ;;
                    esac
                }
                eval "$cmd"
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo");
        var target = tmp.resolve("data");
        var request = DesktopBridge.JSON.readValue("""
                {"id":2,"op":"file-range","session":1,"folder":"Download","paths":["a's.mp4"],
                 "range":{"version":"5368709120|42|mtime|ctime","offset":4294967301,"count":4}}
                """, DesktopBridge.Request.class);
        var command = new DesktopBridge.Request(2, request.op(), 1, request.folder(), request.paths(), null,
                target.toString(), request.range());
        assertFalse(DesktopBridge.transfer(command));
        assertEquals(true, DesktopBridge.perform(command, null, files));
        assertArrayEquals(new byte[]{65, 0, 66, 67}, Files.readAllBytes(target));
        assertThrows(IOException.class, () -> DesktopBridge.perform(command, null, files));
        Files.delete(target);
        assertThrows(IOException.class, () -> files.readRange(PhoneFiles.ROOT + "/Download/link.mp4",
                VERSION, 4294967301L, 4, target));
        assertThrows(IOException.class, () -> files.readRange(PhoneFiles.ROOT + "/Download/a's.mp4",
                VERSION + "changed", 4294967301L, 4, target));
        for (String marker : List.of("full", "short")) {
            Files.createFile(tmp.resolve(marker));
            assertThrows(IOException.class, () -> DesktopBridge.perform(command, null, files));
            assertFalse(Files.exists(target));
            Files.delete(tmp.resolve(marker));
        }
        try (var paths = Files.list(tmp)) {
            assertTrue(paths.noneMatch(p -> p.toString().endsWith(".part")));
        }
    }
}
