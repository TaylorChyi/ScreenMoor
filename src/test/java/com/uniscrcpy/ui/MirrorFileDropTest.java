package com.uniscrcpy.ui;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class MirrorFileDropTest {
    @TempDir Path folder;

    @Test
    void imagesOfferGalleryAndFoldersStayInDownloads() throws Exception {
        Path image = Files.createFile(folder.resolve("photo.HEIC"));
        Path other = Files.createFile(folder.resolve("document.pdf"));
        assertThat(MirrorFileDrop.onlyGalleryImages(List.of(image))).isTrue();
        assertThat(MirrorFileDrop.onlyGalleryImages(List.of(image, other))).isFalse();
        assertThat(MirrorFileDrop.onlyGalleryImages(List.of(folder))).isFalse();
    }

    @Test
    void rejectsSymlinksAndDeduplicatesFinderPaths() throws Exception {
        Path image = Files.createFile(folder.resolve("photo.png"));
        Path link = Files.createSymbolicLink(folder.resolve("link.png"), image);
        assertThat(MirrorFileDrop.accepted(List.of(image.toFile(), image.toFile())))
                .containsExactly(image);
        assertThat(MirrorFileDrop.accepted(List.of(image.toFile(), link.toFile())))
                .isEmpty();
    }
}
