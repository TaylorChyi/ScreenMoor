package com.uniscrcpy.core.decode;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.nio.ByteBuffer;

/**
 * One H.264 Annex B access unit received from the phone. The parameter sets
 * are kept separately for decoder configuration. {@link #avcc()} creates the
 * length-prefixed sample accepted by VideoToolbox only when requested.
 */
public final class AvcAccessUnit {
    private static final int MAX_PACKET_BYTES = 64 * 1024 * 1024;
    private static final int MAX_NAL_UNITS = 256;
    private static final int MAX_PARAMETER_BYTES = 65_535;
    private static final byte[] START_CODE = {0, 0, 0, 1};

    private record Nal(int offset, int length) { }

    private final byte[] source;
    private final List<Nal> sampleNals;
    private final byte[] sps;
    private final byte[] pps;
    private final boolean hasPicture;
    private final boolean keyframe;
    private final int sampleBytes;

    private AvcAccessUnit(byte[] source, List<Nal> sampleNals, byte[] sps, byte[] pps,
                          boolean hasPicture, boolean keyframe, int sampleBytes) {
        this.source = source;
        this.sampleNals = List.copyOf(sampleNals);
        this.sps = sps;
        this.pps = pps;
        this.hasPicture = hasPicture;
        this.keyframe = keyframe;
        this.sampleBytes = sampleBytes;
    }

    /** Parses one complete packet. The caller must leave the source array unchanged until conversion. */
    public static AvcAccessUnit parse(byte[] data) {
        if (data == null || data.length == 0 || data.length > MAX_PACKET_BYTES) {
            throw new IllegalArgumentException("invalid H.264 packet length");
        }
        int first = startCode(data, 0);
        if (first < 0 || !onlyZeros(data, 0, first)) {
            throw new IllegalArgumentException("H.264 packet needs an Annex B start code");
        }

        List<Nal> sample = new ArrayList<>();
        byte[] sps = null;
        byte[] pps = null;
        boolean picture = false;
        boolean idr = false;
        int sampleBytes = 0;
        int nonempty = 0;
        int start = first;
        int count = 0;
        while (start >= 0) {
            if (++count > MAX_NAL_UNITS) {
                throw new IllegalArgumentException("too many H.264 NAL units");
            }
            int payload = start + startCodeLength(data, start);
            int next = startCode(data, payload);
            int end = next < 0 ? data.length : next;
            while (end > payload && data[end - 1] == 0) {
                end--; // Annex B trailing_zero_8bits, including empty final padding.
            }
            if (end > payload) {
                nonempty++;
                int header = data[payload] & 0xff;
                int type = header & 0x1f;
                if ((header & 0x80) != 0 || type == 0) {
                    throw new IllegalArgumentException("invalid H.264 NAL header");
                }
                int length = end - payload;
                if (type == 7 || type == 8) {
                    if (length < 2 || length > MAX_PARAMETER_BYTES) {
                        throw new IllegalArgumentException("invalid H.264 parameter set length");
                    }
                    byte[] parameter = Arrays.copyOfRange(data, payload, end);
                    if (type == 7) sps = parameter;
                    else pps = parameter;
                } else {
                    if (length > MAX_PACKET_BYTES - sampleBytes - 4) {
                        throw new IllegalArgumentException("oversized H.264 sample");
                    }
                    sample.add(new Nal(payload, length));
                    sampleBytes += 4 + length;
                    if (type >= 1 && type <= 5) picture = true;
                    if (type == 5) idr = true;
                }
            }
            start = next;
        }
        if (nonempty == 0) {
            throw new IllegalArgumentException("H.264 packet has no NAL unit");
        }
        return new AvcAccessUnit(data, sample, sps, pps, picture, idr, sampleBytes);
    }

    public boolean hasPicture() { return hasPicture; }
    public boolean keyframe() { return keyframe; }
    public byte[] sps() { return sps == null ? null : sps.clone(); }
    public byte[] pps() { return pps == null ? null : pps.clone(); }
    public int sampleBytes() { return sampleBytes; }

    /** Returns a VideoToolbox sample with big-endian NAL lengths and no parameter sets. */
    public byte[] avcc() {
        byte[] result = new byte[sampleBytes];
        writeAvcc(ByteBuffer.wrap(result));
        return result;
    }

    /** Writes into a caller-owned buffer, with no sample allocation in this method. */
    public void writeAvcc(ByteBuffer target) {
        if (target == null || target.isReadOnly() || target.remaining() < sampleBytes) {
            throw new IllegalArgumentException("H.264 sample destination is unavailable or too small");
        }
        for (Nal nal : sampleNals) {
            int size = nal.length;
            target.put((byte) (size >>> 24));
            target.put((byte) (size >>> 16));
            target.put((byte) (size >>> 8));
            target.put((byte) size);
            target.put(source, nal.offset, size);
        }
    }

    /** Creates Annex B decoder configuration after both parameter sets are available. */
    public static byte[] parameters(byte[] sps, byte[] pps) {
        checkParameter(sps, 7);
        checkParameter(pps, 8);
        byte[] result = new byte[START_CODE.length * 2 + sps.length + pps.length];
        System.arraycopy(START_CODE, 0, result, 0, START_CODE.length);
        System.arraycopy(sps, 0, result, START_CODE.length, sps.length);
        int second = START_CODE.length + sps.length;
        System.arraycopy(START_CODE, 0, result, second, START_CODE.length);
        System.arraycopy(pps, 0, result, second + START_CODE.length, pps.length);
        return result;
    }

    private static void checkParameter(byte[] parameter, int type) {
        if (parameter == null || parameter.length < 2 || parameter.length > MAX_PARAMETER_BYTES
                || (parameter[0] & 0x80) != 0 || (parameter[0] & 0x1f) != type) {
            throw new IllegalArgumentException("missing or invalid H.264 parameter set");
        }
    }

    private static boolean onlyZeros(byte[] data, int begin, int end) {
        for (int i = begin; i < end; i++) {
            if (data[i] != 0) return false;
        }
        return true;
    }

    private static int startCode(byte[] data, int begin) {
        for (int i = begin; i + 2 < data.length; i++) {
            if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) return i;
            if (i + 3 < data.length && data[i] == 0 && data[i + 1] == 0
                    && data[i + 2] == 0 && data[i + 3] == 1) return i;
        }
        return -1;
    }

    private static int startCodeLength(byte[] data, int at) {
        return data[at + 2] == 1 ? 3 : 4;
    }
}
