package com.uniscrcpy.adapter.harmony;

import org.junit.jupiter.api.Test;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class PuraMediaTest {
    @Test
    void documentReadHasConstantRoundTripsAndRejectsChanges(@org.junit.jupiter.api.io.TempDir Path tmp) throws IOException {
        Path docs = Files.createDirectories(tmp.resolve("Docs/A/B"));
        Files.writeString(docs.resolve("a's.txt"), "demo");
        Files.createSymbolicLink(docs.resolve("alias"), docs.resolve("a's.txt"));
        Files.createSymbolicLink(tmp.resolve("Docs/link"), docs);
        Path hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                cd "$(dirname "$0")" || exit 1
                echo call >> count
                if [ "$3" = file ]; then
                    printf demo > "$6"
                    if [ -e change ]; then touch changed; fi
                    exit 0
                fi
                cmd=$(printf '%s' "$4" | sed 's|/storage/media/100/local/files/Docs|./Docs|g')
                stat() { if [ -e ../../../changed ]; then echo '4|1|new|2'; else echo '4|1|old|1'; fi; }
                eval "$cmd"
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo");
        String remote = PhoneFiles.ROOT + "/A/B/a's.txt";
        Path local = tmp.resolve("copy");
        String version = files.readFile(remote, local, 4);
        assertEquals(3, Files.readAllLines(tmp.resolve("count")).size());
        assertEquals(version, files.fileVersion(remote));
        assertEquals(4, Files.readAllLines(tmp.resolve("count")).size());
        assertThrows(IOException.class, () -> files.fileVersion(PhoneFiles.ROOT + "/link/a's.txt"));
        assertThrows(IOException.class, () -> files.fileVersion(PhoneFiles.ROOT + "/A/B/alias"));
        Files.delete(local);
        assertThrows(IOException.class, () -> files.readFile(remote, local, 3));
        Files.createFile(tmp.resolve("change"));
        assertThrows(IOException.class, () -> files.readFile(remote, local, 4));
        assertFalse(Files.exists(local));
    }

    @Test
    void onlyConnectedUsbDevicesMayTriggerMediaAccess() {
        String listing = "phone-one\tUSB\tConnected\tdevice\n"
                + "phone-two TCP Connected device\n"
                + "phone-three USB Offline device\n"
                + "127.0.0.1:5555 TCP Connected emulator\n"
                + "phone-one USB Connected device\n"
                + "[Empty]\n";
        var hdc = new HdcClient(Path.of("hdc"), (cmd, t) -> {
            assertEquals(List.of("hdc","list","targets","-v"),cmd);
            return new com.uniscrcpy.util.ProcessRunner.Result(0, listing, "", false, 1);
        });
        assertEquals(List.of("phone-one"), hdc.listUsbTargets());
    }

    @Test
    void activeDisplayBoundsUseCurrentPanelAndRejectMalformedData() {
        assertArrayEquals(new int[]{980, 980}, HdcClient.parseActiveDisplay(
                "DisplayManager\nBounds<L,T,W,H>: 0, 0, 980, 980\n").orElseThrow());
        assertArrayEquals(new int[]{1320, 2120}, HdcClient.parseActiveDisplay(
                "Bounds<L,T,W,H>: 0, 0, 2120, 1320").orElseThrow());
        assertTrue(HdcClient.parseActiveDisplay("Bounds<L,T,W,H>: 1, 0, 980, 980").isEmpty());
        assertTrue(HdcClient.parseActiveDisplay("Bounds<L,T,W,H>: 0, 0, 0, 980").isEmpty());
        assertTrue(HdcClient.parseActiveDisplay("Bounds<L,T,W,H>: 0, 0, xx, 980").isEmpty());
    }

    @Test
    void galleryRequiresCompletionAndSkipsUnsafeOrEmptyRows() throws IOException {
        String rows = "20 100 ./普通相册/有 空格.jpg\n"
                + "50 300 ./旅行/影片.mp4\n"
                + "9 500 ./旅行/../escape.jpg\n"
                + "0 900 ./旅行/空.jpg\n"
                + "8 400 ./../escape.jpg\n"
                + "11 350 ./旅行/.hidden.png\n"
                + "10 200 ./旅行/unsupported.txt\n";
        assertThrows(IOException.class, () -> PhoneGallery.parse(rows));
        List<PhoneGallery.Asset> assets = PhoneGallery.parse(rows + "PURA_INDEX_DONE\n");
        assertEquals(2, assets.size());
        assertEquals("影片.mp4", assets.get(0).name());
        assertTrue(assets.get(0).video());
        assertEquals("有 空格.jpg", assets.get(1).name());
        assertFalse(assets.get(1).video());
        assertEquals(20, assets.get(1).size());
    }

    @Test
    void gallerySortsEqualTimestampsByName() throws IOException {
        List<PhoneGallery.Asset> assets = PhoneGallery.parse(
                "1 7 ./相册/b.png\n1 7 ./相册/a.png\nPURA_INDEX_DONE\n");
        assertEquals(List.of("a.png", "b.png"), assets.stream().map(PhoneGallery.Asset::name).toList());
    }

    @Test
    void staleSizeRequiresAnExactIndependentDigest(@org.junit.jupiter.api.io.TempDir Path tmp) throws IOException {
        var file = Files.writeString(tmp.resolve("sample"), "abc");
        String expected = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  -\r\n";
        assertTrue(PhoneGallery.matchesOriginal(file, expected));
        assertFalse(PhoneGallery.matchesOriginal(file, "error\n"+expected));
        assertFalse(PhoneGallery.matchesOriginal(file, expected + expected));
        assertFalse(PhoneGallery.matchesOriginal(Files.writeString(file,"ab"), expected));
        assertFalse(PhoneGallery.matchesOriginal(Files.writeString(file,"abd"), expected));
        Files.writeString(file,"");
        assertFalse(PhoneGallery.matchesOriginal(file, PhoneGallery.digest(file)+"  -"));
    }

    @Test
    void nestedFolderUsesOneGuardedShellAndRequiresCompletion(@org.junit.jupiter.api.io.TempDir Path tmp) throws IOException {
        // Execute only the generated guards in a synthetic Docs tree. macOS find
        // lacks Toybox printf, so supply the final rows from a shell function.
        Path docs = Files.createDirectories(tmp.resolve("Docs"));
        Files.createDirectories(docs.resolve("A/B's trip"));
        Files.createSymbolicLink(docs.resolve("alias"), docs.resolve("A"));
        Files.createSymbolicLink(docs.resolve("A/alias"), docs.resolve("A/B's trip"));
        Path hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                cd "$(dirname "$0")" || exit 1
                echo call >> count
                cmd=$(printf '%s' "$4" | sed 's|/storage/media/100/local/files/Docs|./Docs|g')
                find() {
                    printf 'sub|drwx|42\\nphoto|1.jpg|-rw|20\\nlink|lrw|1\\n'
                    test ! -e ../../../incomplete
                }
                eval "$cmd"
                exit 0
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo");
        var folder = PhoneFiles.ROOT + "/A/B's trip";
        assertEquals(List.of(new PhoneFiles.Entry("sub", true, 0),
                new PhoneFiles.Entry("photo|1.jpg", false, 20)), files.list(folder));
        assertEquals(1, Files.readAllLines(tmp.resolve("count")).size());
        assertThrows(IOException.class, () -> files.list(PhoneFiles.ROOT + "/alias/B's trip"));
        assertThrows(IOException.class, () -> files.list(PhoneFiles.ROOT + "/A/alias"));
        assertThrows(IOException.class, () -> files.list(PhoneFiles.ROOT + "/missing"));
        Files.createFile(tmp.resolve("incomplete"));
        assertThrows(IOException.class, () -> files.list(folder));
    }

    @Test
    void displayIndexUsesWholeSecondsAndFallsBackForUnsupportedFormat(@org.junit.jupiter.api.io.TempDir Path tmp) throws IOException {
        Path hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                case "$4" in
                    *-printf*) printf '99 123.999000000 ./Album/a.jpg\\nPURA_INDEX_DONE\\r\\n' ;;
                    *) exit 1 ;;
                esac
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var gallery = new PhoneGallery(new HdcClient(hdc), "demo");
        assertEquals(List.of(new PhoneGallery.Asset("Album", "a.jpg", 99, 123)), gallery.displayList());
        Files.writeString(hdc, """
                #!/bin/sh
                case "$4" in
                    *-printf*) echo '99 unsupported ./Album/a.jpg' ;;
                    *) echo '99 123 ./Album/a.jpg' ;;
                esac
                echo PURA_INDEX_DONE
                """);
        assertEquals(gallery.list(), gallery.displayList());
    }

    @Test
    void filePathsRejectEscapeBeforeAnyDeviceCommand() {
        PhoneFiles files = new PhoneFiles(new HdcClient(Path.of("unused-hdc")), "TEST_SERIAL");
        for (String bad : List.of("/tmp", PhoneFiles.ROOT + "2", PhoneFiles.ROOT + "/../secret",
                PhoneFiles.ROOT + "/./Download", PhoneFiles.ROOT + "//Download")) {
            assertThrows(IOException.class, () -> files.list(bad), bad);
            assertThrows(IOException.class, () -> files.download(bad, Path.of("unused-local")), bad);
            assertThrows(IOException.class, () -> files.upload(Path.of("unused-local"), bad), bad);
        }
    }

    @Test
    void sessionDoesNotChangeSleepPolicyOrPersistUiDump() throws IOException {
        String connection = Files.readString(Path.of("src/main/java/com/uniscrcpy/adapter/harmony/HarmonyConnection.java"));
        String client = Files.readString(Path.of("src/main/java/com/uniscrcpy/adapter/harmony/HdcClient.java"));
        assertFalse(connection.contains("power-shell"));
        assertFalse(connection.contains("holdDeviceAwake("));
        assertFalse(connection.contains("uiDumpBounds("));
        assertFalse(client.contains("shell(sn, \"uitest dumpLayout"));
        assertFalse(client.contains("uniscrcpy_uidump.json"));
        String display = Files.readString(Path.of("src/main/java/com/uniscrcpy/adapter/harmony/HarmonyDisplay.java"));
        assertTrue(connection.contains("hdc.activeDisplay("));
        assertFalse(display.contains("uiDumpBounds("));
        assertFalse(display.contains("dumpLayout"));
        assertFalse(display.contains("power-shell"));
    }
}
