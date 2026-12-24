package com.uniscrcpy.core.decode;

import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.ffmpeg.swscale.SwsContext;

import static org.bytedeco.ffmpeg.global.avutil.*;
import static org.bytedeco.ffmpeg.global.swscale.*;

/** Colour inputs can change on a stream restart even at the same resolution. */
record MirrorColour(int format, int matrix, boolean fullRange) {
    private static final int UNITY = 1 << 16;
    // Soften vivid colours during YUV conversion without dimming neutral text.
    private static final int SATURATION = Math.round(0.86f * UNITY);

    static MirrorColour from(AVFrame frame) {
        int matrix = switch (frame.colorspace()) {
            case AVCOL_SPC_BT709 -> SWS_CS_ITU709;
            case AVCOL_SPC_BT2020_NCL -> SWS_CS_BT2020;
            case AVCOL_SPC_FCC -> SWS_CS_FCC;
            case AVCOL_SPC_SMPTE240M -> SWS_CS_SMPTE240M;
            default -> SWS_CS_DEFAULT; // Includes BT.601 and untagged streams.
        };
        boolean full = frame.color_range() == AVCOL_RANGE_JPEG || switch (frame.format()) {
            case AV_PIX_FMT_YUVJ420P, AV_PIX_FMT_YUVJ422P, AV_PIX_FMT_YUVJ444P,
                 AV_PIX_FMT_YUVJ440P, AV_PIX_FMT_YUVJ411P -> true;
            default -> false;
        };
        return new MirrorColour(frame.format(), matrix, full);
    }

    boolean apply(SwsContext scaler) {
        var coefficients = sws_getCoefficients(matrix);
        return sws_setColorspaceDetails(scaler, coefficients, fullRange ? 1 : 0,
                coefficients, 1, 0, UNITY, SATURATION) >= 0;
    }
}
