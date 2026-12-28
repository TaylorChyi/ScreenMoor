package com.uniscrcpy.core.decode;

import com.uniscrcpy.diag.DiagnosticEvent.Type;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.function.BiConsumer;
import org.slf4j.LoggerFactory;

/** Serial H.264 stream. Only the worker that feeds a picture may replace or release its decoder. */
final class AvcPlayback implements AutoCloseable {
    private final Path library;
    private final Runnable requestPicture;
    private final BiConsumer<Type, String> report;
    private byte[] sequence, picture;
    private boolean softwareOnly, waiting = true;
    private long retryAfter;
    private MacVideo hardware;
    private H264Decoder software;
    private volatile String backend = "pending";

    AvcPlayback(Path library, Runnable requestPicture, BiConsumer<Type, String> report) {
        this.library = library;
        this.requestPicture = requestPicture;
        this.report = report;
    }

    String backend() { return backend; }

    void lostReference() {
        waiting = true;
        long now = System.nanoTime();
        if (retryAfter == 0 || now - retryAfter >= 0) {
            retryAfter = now + 500_000_000L;
            requestPicture.run();
        }
    }

    VideoFrame accept(byte[] bytes, AvcAccessUnit access, byte[] sps, byte[] pps, boolean lost, int[] hint) {
        if ((sps != null && !Arrays.equals(sps, sequence)) || (pps != null && !Arrays.equals(pps, picture))) {
            if (hardware != null || software != null)
                report.accept(Type.PARAM_SETS_CHANGED, "H.264 configuration changed");
            discardDecoder();
            if (sps != null) sequence = sps;
            if (pps != null) picture = pps;
        }
        if (lost && !access.keyframe()) lostReference();
        if (!access.hasPicture()) return null;
        if (sequence == null || picture == null || (waiting && !access.keyframe())) {
            lostReference();
            return null;
        }
        waiting = false;
        int width = hint != null && hint.length == 2 ? hint[0] : 0;
        int height = hint != null && hint.length == 2 ? hint[1] : 0;
        if (!softwareOnly && library != null) {
            try {
                if (hardware == null) {
                    hardware = new MacVideo(library, sequence, picture);
                    report.accept(Type.DECODER_CREATED, "H.264 VideoToolbox");
                }
                VideoFrame frame = hardware.decode(access, width, height);
                backend = "videotoolbox-metal";
                return frame;
            } catch (RuntimeException | LinkageError failure) {
                softwareOnly = true;
                backend = "pending";
                if (hardware != null) hardware.close();
                hardware = null;
                report.accept(Type.DECODE_FAILURE, "VideoToolbox fallback: " + failure.getClass().getSimpleName());
                LoggerFactory.getLogger(AvcPlayback.class).warn("Using software video after {}", failure.getClass().getSimpleName());
                // A fresh software decoder cannot interpret deltas from a hardware session.
                if (!access.keyframe()) {
                    lostReference();
                    return null;
                }
            }
        }
        if (software == null) {
            software = new H264Decoder(AvcAccessUnit.parameters(sequence, picture), 1);
            report.accept(Type.DECODER_CREATED, "H.264 FFmpeg");
        }
        backend = "ffmpeg";
        VideoFrame result = software.decode(bytes, width, height);
        if (result == null) {
            report.accept(Type.DECODE_FAILURE, "H.264 software decoder returned no picture");
            lostReference();
        }
        return result;
    }

    // Reconnects on the same phone may start with an IDR and no parameter sets.
    void reset() {
        discardDecoder();
        softwareOnly = false;
    }

    private void discardDecoder() {
        if (hardware != null) hardware.close();
        if (software != null) software.close();
        hardware = null;
        software = null;
        waiting = true;
        retryAfter = 0;
        backend = "pending";
    }

    @Override public void close() {
        reset();
        sequence = picture = null;
    }
}
