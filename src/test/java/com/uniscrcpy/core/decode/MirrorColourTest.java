package com.uniscrcpy.core.decode;

import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.javacpp.DoublePointer;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;
import static org.bytedeco.ffmpeg.global.avutil.*;
import static org.bytedeco.ffmpeg.global.swscale.*;

class MirrorColourTest {
    @Test
    void followsStreamTagsAndLegacyFullRange() {
        try (var frame = new AVFrame()) {
            frame.format(AV_PIX_FMT_YUV420P).colorspace(AVCOL_SPC_UNSPECIFIED)
                    .color_range(AVCOL_RANGE_UNSPECIFIED);
            assertThat(MirrorColour.from(frame))
                    .isEqualTo(new MirrorColour(AV_PIX_FMT_YUV420P, SWS_CS_DEFAULT, false));
            frame.colorspace(AVCOL_SPC_BT709).color_range(AVCOL_RANGE_JPEG);
            assertThat(MirrorColour.from(frame))
                    .isEqualTo(new MirrorColour(AV_PIX_FMT_YUV420P, SWS_CS_ITU709, true));
            frame.format(AV_PIX_FMT_YUVJ420P).color_range(AVCOL_RANGE_UNSPECIFIED);
            assertThat(MirrorColour.from(frame).fullRange()).isTrue();
        }
    }

    @Test
    void softensRedAndPreservesNeutralLevels() {
        var src = av_frame_alloc();
        var dst = av_frame_alloc();
        var scaler = sws_getContext(32, 32, AV_PIX_FMT_YUV420P, 32, 32, AV_PIX_FMT_ARGB,
                SWS_BILINEAR, null, null, (DoublePointer) null);
        try {
            src.width(32).height(32).format(AV_PIX_FMT_YUV420P).color_range(AVCOL_RANGE_MPEG);
            dst.width(32).height(32).format(AV_PIX_FMT_ARGB);
            assertThat(av_frame_get_buffer(src, 32)).isZero();
            assertThat(av_frame_get_buffer(dst, 32)).isZero();
            assertThat(MirrorColour.from(src).apply(scaler)).isTrue();
            checkPixel(src, dst, scaler, 81, 90, 240, 229, 11, 11);
            checkPixel(src, dst, scaler, 16, 128, 128, 0, 0, 0);
            checkPixel(src, dst, scaler, 235, 128, 128, 255, 255, 255);
            src.color_range(AVCOL_RANGE_JPEG);
            assertThat(MirrorColour.from(src).apply(scaler)).isTrue();
            checkPixel(src, dst, scaler, 16, 128, 128, 16, 16, 16);
        } finally {
            sws_freeContext(scaler);
            av_frame_free(src);
            av_frame_free(dst);
        }
    }

    private static void checkPixel(AVFrame src, AVFrame dst, org.bytedeco.ffmpeg.swscale.SwsContext scaler,
                                   int y, int u, int v, int... expected) {
        int[] values = {y, u, v};
        for (int i = 0; i < 3; i++) {
            src.data(i).capacity((long) src.linesize(i) * (i == 0 ? 32 : 16)).fill(values[i]);
        }
        assertThat(sws_scale(scaler, src.data(), src.linesize(), 0, 32, dst.data(), dst.linesize())).isEqualTo(32);
        for (int i = 0; i < 3; i++) {
            assertThat(dst.data(0).get(i + 1) & 255).isBetween(expected[i] - 2, expected[i] + 2);
        }
    }
}
