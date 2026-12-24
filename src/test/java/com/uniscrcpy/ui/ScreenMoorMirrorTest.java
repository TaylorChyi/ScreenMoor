package com.uniscrcpy.ui;

import org.junit.jupiter.api.Test;
import static org.assertj.core.api.Assertions.assertThat;

class ScreenMoorMirrorTest {
    @Test void repeatedRotationDoesNotGrowTheViewport() {
        double edge = 660;
        for (int i=0; i<20; i++) {
            boolean portrait = i % 2 == 0;
            var size = ScreenMoorMirror.videoSize(portrait ? 411.0 / 660 : 660.0 / 411, edge, 1200, 800);
            assertThat(size).containsExactly(portrait ? 411 : 660, portrait ? 660 : 411);
            edge = Math.max(size[0], size[1]);
        }
    }

    @Test void foldAndSmallDisplaysFitWithoutCropping() {
        assertThat(ScreenMoorMirror.videoSize(1.5, 900, 600, 700)).containsExactly(600, 400);
        assertThat(ScreenMoorMirror.videoSize(0.9, 900, 900, 600)).containsExactly(540, 600);
        assertThat(ScreenMoorMirror.videoSize(1, 800, 700, 500)).containsExactly(500, 500);
    }
}
