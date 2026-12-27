package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.HdcClient;
import com.uniscrcpy.adapter.harmony.PhoneFiles;
import com.uniscrcpy.adapter.harmony.PhoneGallery;
import com.uniscrcpy.adapter.harmony.PhoneGallery.Asset;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import static org.junit.jupiter.api.Assertions.*;

class DesktopBridgeTest {
    @Test void wireFormatSupportsNativeGalleryAndRejectsMisplacedPaths() {
        var media = new Asset("相机","IMG_42.mp4",948,12345);
        assertTrue(new DesktopBridge.Media(media).video());
        var q = DesktopBridge.JSON.readValue("""
                {"id":81,"session":1,"op":"export","items":[{"album":"相机","name":"IMG_42.mp4","size":948,"modified":12345}],"destination":"/tmp"}
                """, DesktopBridge.Request.class);
        assertEquals(List.of(media),q.items());
        assertTrue(DesktopBridge.transfer(q));
        var bad = new DesktopBridge.Request(1,"files",1,"Download/../other",null,null,null);
        assertThrows(IOException.class,() -> DesktopBridge.perform(bad,null,null));
        var large = new Asset("Camera", "large.mp4", 64L*1024*1024+1, 1);
        var q2 = new DesktopBridge.Request(2,"preview",1,"",null,List.of(large),"/tmp");
        assertThrows(IOException.class,() -> DesktopBridge.perform(q2,null,null));
        var other = new DesktopBridge.Request(3,"unknown",1,"",null,null,null);
        assertThrows(IOException.class,() -> DesktopBridge.perform(other,null,null));
    }
    @Test void connectionScanIsSingleUseAndCannotSurviveRefreshExpiryOrReconnect() {
        var bridge = new DesktopBridge();
        var assets = List.of(new Asset("Camera", "test.jpg", 10, 1));
        try {
            bridge.offerScan(1, assets);
            var fresh = bridge.takeScan(1, System.nanoTime());
            assertSame(assets, fresh.items());
            assertFalse(fresh.needsRefresh(System.nanoTime()));
            assertNull(bridge.takeScan(1, System.nanoTime()));
            bridge.offerScan(1, assets);
            assertNull(bridge.takeScan(2, System.nanoTime()));
            bridge.offerScan(2, assets);
            long later = System.nanoTime() + 9_000_000_000L;
            var snapshot = bridge.takeScan(2, later);
            assertSame(assets, snapshot.items());
            assertTrue(snapshot.needsRefresh(later));
            assertNull(bridge.takeScan(2, later));
            bridge.offerScan(2, assets);
            assertNull(bridge.takeScan(2, System.nanoTime() + 61_000_000_000L));
            bridge.offerScan(2, assets);
            bridge.discardScan();
            assertNull(bridge.takeScan(2, System.nanoTime()));
        } finally { bridge.close(); }
    }

    @Test void videoPreviewReceivesTheOriginal(@TempDir Path dir) throws IOException {
        var hdc = Files.writeString(dir.resolve("test-hdc"), """
                #!/bin/sh
                test "$3 $4" = "file recv" || exit 1
                test "$5" = "/mnt/data/100/media_fuse/Photo/Camera/clip.mp4" || exit 2
                printf demo > "$6"
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var target = dir.resolve("preview.mp4");
        var request = new DesktopBridge.Request(8,"preview",1,"",null,
                List.of(new Asset("Camera","clip.mp4",4,1)),target.toString());
        assertEquals(true, DesktopBridge.perform(request, new PhoneGallery(new HdcClient(hdc), "demo"), null));
        assertEquals("demo", Files.readString(target));
    }

    @Test void desktopConflictsKeepOriginalAndValidateRename(@TempDir Path directory) throws IOException {
        assertNull(DesktopBridge.deviceKey(""));
        assertNotEquals(DesktopBridge.deviceKey("one"), DesktopBridge.deviceKey("two"));
        assertEquals(DesktopBridge.deviceKey("one"), DesktopBridge.deviceKey("one"));
        var file = Files.writeString(directory.resolve("demo.jpg"), "original");
        var hdc = Files.writeString(directory.resolve("hdc"), """
                #!/bin/sh
                test "$3 $4" = "file recv" || exit 1
                printf test > "$6"
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var gallery = new PhoneGallery(new HdcClient(hdc), "demo");
        var original = List.of(new Asset("Camera", "demo.jpg", 4, 1));
        for (String invalid : List.of("../out.jpg", "", "/tmp/out", "bad\\file", "a:b", ".hidden")) {
            var request = new DesktopBridge.Request(1,"export",1,null,null,original,directory.toString(),null,invalid);
            assertThrows(IOException.class, () -> DesktopBridge.perform(request,gallery,null));
        }
        var duplicate = new DesktopBridge.Request(1,"export",1,null,null,original,directory.toString());
        assertTrue(((DesktopBridge.TransferReceipt) DesktopBridge.perform(duplicate,gallery,null)).conflict());
        var rename = new DesktopBridge.Request(2,"export",1,null,null,original,directory.toString(),null,"demo 2.jpg");
        var done = (DesktopBridge.TransferReceipt) DesktopBridge.perform(rename,gallery,null);
        assertFalse(done.conflict());
        assertEquals(1,done.succeeded());
        assertEquals("original",Files.readString(file));
        assertEquals("test",Files.readString(directory.resolve("demo 2.jpg")));
        var download = new DesktopBridge.Request(1,"download",1,"Download",List.of("demo.jpg"),null,directory.toString());
        assertTrue(((DesktopBridge.TransferReceipt) DesktopBridge.perform(download,null,null)).conflict());
    }

    @Test void desktopUploadProtectsFilesAndFolders(@TempDir Path dir) throws IOException {
        var root = Files.createDirectories(dir.resolve("Docs/Download"));
        var existing = Files.writeString(root.resolve("photo.jpg"), "original");
        var upload = Files.writeString(dir.resolve("photo.jpg"), "incoming");
        var folder = Files.createDirectory(dir.resolve("Trip"));
        Files.createDirectory(root.resolve("Trip"));
        Files.writeString(folder.resolve("notes.txt"), "notes");
        var hdc = Files.writeString(dir.resolve("test-hdc"), """
                #!/bin/sh
                cd "$(dirname "$0")" || exit 2
                case "$3" in
                    shell) printf '%s' "$4" | sed 's|/storage/media/100/local/files/Docs|./Docs|g;s|^stat -c %s |wc -c < |' | /bin/sh ;;
                    file) test "$4" = send || exit 2
                          dest=$(printf '%s' "$6" | sed 's|/storage/media/100/local/files/Docs|./Docs|g')
                          test ! -e "$dest" && cp "$5" "$dest" ;;
                    *) exit 1 ;;
                esac
                """);
        assertTrue(hdc.toFile().setExecutable(true,true));
        var files = new PhoneFiles(new HdcClient(hdc),"demo");
        class Upload {
            DesktopBridge.TransferReceipt send(Path source, String name) throws IOException {
                var req = new DesktopBridge.Request(1,"upload",1,"Download",
                        List.of(source.toString()),null,null,null,name);
                return (DesktopBridge.TransferReceipt) DesktopBridge.perform(req,null,files);
            }
        }
        var task = new Upload();
        assertTrue(task.send(upload,null).conflict());
        assertTrue(task.send(folder,null).conflict());
        assertEquals(1,task.send(upload,"photo 2.jpg").succeeded());
        assertEquals(1,task.send(folder,"Trip 2").succeeded());
        assertEquals("original",Files.readString(existing));
        assertEquals("incoming",Files.readString(root.resolve("photo 2.jpg")));
        assertFalse(Files.exists(root.resolve("Trip/notes.txt")));
        assertEquals("notes",Files.readString(root.resolve("Trip 2/notes.txt")));
    }

    @Test void batchReportsIncompleteTransfers() {
        assertEquals(new DesktopBridge.TransferReceipt(2,3,"已存在",false), DesktopBridge.each(List.of(1,2,3), item -> {
            if (item==2) throw new IOException("已存在");
        }));
        var complete = DesktopBridge.each(List.of(1,2,3), item -> {});
        assertEquals(new DesktopBridge.TransferReceipt(3,3,"",false), complete);
        assertEquals(DesktopBridge.JSON.readTree("""
                {"succeeded":3,"total":3,"lastError":"","cancelled":false,"conflict":false}
                """), DesktopBridge.JSON.valueToTree(complete));
        assertEquals(new DesktopBridge.TransferReceipt(0,0,"",false),
                DesktopBridge.each(List.<Integer>of(), item -> {}));
    }
    @Test void exactFileDownloadRejectsInvalidRemoteNamesAndFolders() {
        var badName = new DesktopBridge.Request(4,"download-one",1,"Download",
                List.of("../other"),null,"/tmp/other");
        assertFalse(DesktopBridge.transfer(badName));
        assertThrows(IOException.class,() -> DesktopBridge.perform(badName,null,null));
        var badFolder = new DesktopBridge.Request(5,"download-one",1,"Download/../other",
                List.of("file.pdf"),null,"/tmp/file.pdf");
        assertThrows(IOException.class,() -> DesktopBridge.perform(badFolder,null,null));
        var multiple = new DesktopBridge.Request(6,"download-one",1,"Download",
                List.of("one","two"),null,"/tmp/file.pdf");
        assertThrows(IOException.class,() -> DesktopBridge.perform(multiple,null,null));
    }

    @Test void phoneEditsStayInSharedFilesAndRefuseReplacement(@TempDir Path dir) throws IOException {
        var root = Files.createDirectory(dir.resolve("Docs"));
        var download = Files.createDirectory(root.resolve("Download"));
        Files.writeString(download.resolve("a's.pdf"), "first");
        Files.writeString(download.resolve("b.pdf"), "second");
        var hdc = Files.writeString(dir.resolve("test-hdc"), """
                #!/bin/sh
                test "$3" = shell || exit 2
                cd "$(dirname "$0")" || exit 2
                printf '%s' "$4" | sed 's|/storage/media/100/local/files/Docs|./Docs|g' | /bin/sh
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo");
        class Editor {
            void run(String op, String folder, String destination, String... names) throws IOException {
                var q = new DesktopBridge.Request(1, "file-" + op, 1, folder, List.of(names), null, destination);
                assertTrue(DesktopBridge.transfer(q));
                assertEquals(true, DesktopBridge.perform(q, null, files));
            }
        }
        var editor = new Editor();
        editor.run("create", "", null, "Archive");
        editor.run("copy", "", "Archive", "Download");
        assertEquals("first", Files.readString(root.resolve("Archive/Download/a's.pdf")));
        editor.run("copy", "Download", "", "a's.pdf", "b.pdf");
        assertEquals("first", Files.readString(root.resolve("a's.pdf")));
        Files.writeString(root.resolve("b.pdf"), "keep");
        assertThrows(IOException.class, () -> editor.run("copy", "Download", "", "b.pdf"));
        assertEquals("keep", Files.readString(root.resolve("b.pdf")));
        assertEquals("second", Files.readString(download.resolve("b.pdf")));
        assertThrows(IOException.class, () -> editor.run("copy", "", "Download", "Download"));
        assertThrows(IOException.class, () -> editor.run("copy", "", "../outside", "Download"));
        assertThrows(IOException.class, () -> editor.run("rename", "Download", "b.pdf", "a's.pdf"));
        assertEquals("second", Files.readString(download.resolve("b.pdf")));
        editor.run("rename", "Download", "c.pdf", "a's.pdf");
        assertThrows(IOException.class, () -> editor.run("delete", "Download", null, "b.pdf", "../c.pdf"));
        assertThrows(IOException.class, () -> editor.run("move", "", "Download/sub", "Download"));
        editor.run("move", "Download", "Archive", "b.pdf", "c.pdf");
        var archive = root.resolve("Archive");
        assertEquals("first", Files.readString(archive.resolve("c.pdf")));
        assertThrows(IOException.class, () -> editor.run("delete", "", null, "Archive"));
        Files.createSymbolicLink(root.resolve("alias"), archive);
        assertThrows(IOException.class, () -> editor.run("delete", "alias", null, "b.pdf"));
        editor.run("delete", "Archive", null, "b.pdf", "c.pdf");
        assertFalse(Files.exists(archive.resolve("b.pdf")));
        assertFalse(Files.exists(archive.resolve("c.pdf")));
    }

    @Test void promisedFileUsesFindersDestinationWithoutReplacingIt(@TempDir Path dir) throws IOException {
        // Only emulate the file type probes, byte count and recv used by PhoneFiles.
        var hdc = Files.writeString(dir.resolve("test-hdc"), """
                #!/bin/sh
                case "$3 $4" in
                    "shell "*"stat -c "*) printf '4|1|mtime|ctime' ;;
                    "shell if "*"/Download/Trip.pdf"*) printf F ;;
                    "shell if "*) printf D ;;
                    "file recv") test "$5" = "/storage/media/100/local/files/Docs/Download/Trip.pdf" || exit 2
                                 printf demo > "$6" ;;
                    *) exit 1 ;;
                esac
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo");
        var target = dir.resolve("Trip 2.pdf");
        var request = new DesktopBridge.Request(7,"download-one",1,"Download",
                List.of("Trip.pdf"), null, target.toString());
        assertEquals(true, DesktopBridge.perform(request, null, files));
        assertEquals("demo", Files.readString(target));
        Files.writeString(target, "existing");
        assertThrows(IOException.class, () -> DesktopBridge.perform(request, null, files));
        assertEquals("existing", Files.readString(target));
    }
}
