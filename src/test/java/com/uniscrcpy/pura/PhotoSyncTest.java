package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.PhoneGallery.Asset;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import static org.junit.jupiter.api.Assertions.*;

class PhotoSyncTest {
    @Test void recoveryOnlyRemovesAbandonedPrivateStages(@TempDir Path tmp) throws Exception {
        var mode = java.nio.file.attribute.PosixFilePermissions.asFileAttribute(
                java.nio.file.attribute.PosixFilePermissions.fromString("rwx------"));
        var old = Files.createTempDirectory(tmp, "stage-v1-999999-", mode);
        var active = Files.createTempDirectory(tmp, "stage-v1-" + ProcessHandle.current().pid() + "-", mode);
        var legacy = Files.createTempDirectory(tmp, "item-", mode);
        var unexpected = Files.createTempDirectory(tmp, "stage-v1-999999-", mode);
        var receipt = Files.writeString(tmp.resolve("imported.sha256"), "keep");
        Files.createSymbolicLink(unexpected.resolve("link"), receipt);
        Files.writeString(old.resolve(".puralink-1.part"), "partial");
        PhotoSync.reapStages(tmp, System.currentTimeMillis());
        assertTrue(Files.exists(old));
        PhotoSync.reapStages(tmp, System.currentTimeMillis() + 7200000);
        assertFalse(Files.exists(old));
        assertTrue(Files.exists(active) && Files.exists(legacy) && Files.exists(unexpected));
        assertEquals("keep", Files.readString(receipt));
    }

    @Test void automaticPermissionRequestIsOncePerPhone(@TempDir Path tmp) throws Exception {
        assertTrue(PhotoSync.shouldPrompt(tmp, "phone-one", false, false));
        assertFalse(PhotoSync.shouldPrompt(tmp, "phone-one", false, false));
        assertTrue(PhotoSync.shouldPrompt(tmp, "phone-two", false, false));
        assertFalse(PhotoSync.shouldPrompt(tmp, "legacy", true, false));
        assertFalse(PhotoSync.shouldPrompt(tmp, "legacy", false, false));
        assertTrue(PhotoSync.shouldPrompt(tmp, "legacy", true, true));
        try (var files = Files.list(tmp)) {
            assertTrue(files.allMatch(f -> f.getFileName().toString().matches("photos-requested-[a-f0-9]{64}")));
        }
    }

    @Test void libraryConfigRequiresOneAbsoluteAvailableBundle(@TempDir Path tmp) throws Exception {
        var config = tmp.resolve("photos-library.path");
        var library = Files.createDirectory(tmp.resolve("My Photos.photoslibrary"));
        assertNull(PhotoSync.configuredLibrary(config));
        Files.writeString(config, library + "\n");
        assertEquals(library, PhotoSync.configuredLibrary(config));
        Files.writeString(config, library + "\n" + library + "\n");
        assertNull(PhotoSync.configuredLibrary(config));
        Files.writeString(config, "relative.photoslibrary\n");
        assertNull(PhotoSync.configuredLibrary(config));
        Files.writeString(config, tmp.resolve("missing.photoslibrary") + "\n");
        assertNull(PhotoSync.configuredLibrary(config));
        Files.writeString(config, tmp + "\n");
        assertNull(PhotoSync.configuredLibrary(config));
        Files.writeString(config, library + " \n");
        assertNull(PhotoSync.configuredLibrary(config));
    }

    @Test void focusMustBelongToAnUnlockedApp() {
        String prefix = "Focus window: 14\n";
        assertTrue(AutoConnect.safeFocus(prefix + "Clock a b 14 d 0 g 1"));
        for (String app : new String[]{"SCBScreenLock14", "WeChat", "com.tencent.mm", "KeyGuard"})
            assertFalse(AutoConnect.safeFocus(prefix + app + " a b 14 d 0 g 1"));
        assertFalse(AutoConnect.safeFocus(prefix+"Clock a b 19 d 0 g 1"));
        assertFalse(AutoConnect.safeFocus(""));
    }

    @Test void confirmedReceiptsPersistAcrossConnections(@TempDir Path tmp) throws Exception {
        var file = tmp.resolve("receipts");
        var a = new Asset("旅行","海边.jpg",3,123);
        var id = PhotoSync.key("phone-one",a);
        var hash = com.uniscrcpy.adapter.harmony.PhoneGallery.digest(Files.writeString(tmp.resolve("original"),"abc"));
        var one = new PhotoSync.Receipts(file);
        assertFalse(one.known(id));
        one.record(id,hash);
        var two = new PhotoSync.Receipts(file);
        assertTrue(two.known(id));
        assertFalse(two.known(PhotoSync.key("phone-one",new Asset(a.album(),a.name(),3,124))));
        assertFalse(two.known(PhotoSync.key("phone-two",a)));
        assertTrue(two.confirmed(hash));
        assertEquals(hash, DesktopBridge.galleryMedia(List.of(a),"phone-one",file).getFirst().receipt());
        assertNull(DesktopBridge.galleryMedia(List.of(a),"phone-two",file).getFirst().receipt());
        assertNull(DesktopBridge.galleryMedia(List.of(a),"phone-one",tmp).getFirst().receipt());
        var changed = new Asset(a.album(),a.name(),a.size(),125);
        assertNull(DesktopBridge.galleryMedia(List.of(changed),"phone-one",file).getFirst().receipt());
        assertFalse(Files.readString(file).contains(a.name()));
        assertFalse(Files.readString(file).contains("phone-one"));
    }
}
