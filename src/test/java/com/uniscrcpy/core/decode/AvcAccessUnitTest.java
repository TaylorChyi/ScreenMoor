package com.uniscrcpy.core.decode;

import org.junit.jupiter.api.Test;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class AvcAccessUnitTest {
    @Test
    void parameterOnlyPacketsCanArriveSeparately() {
        var sps = AvcAccessUnit.parse(new byte[]{0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1e});
        var pps = AvcAccessUnit.parse(new byte[]{0, 0, 1, 0x68, (byte) 0xce, 0x06});
        assertThat(sps.hasPicture()).isFalse();
        assertThat(sps.avcc()).isEmpty();
        assertThat(pps.hasPicture()).isFalse();
        assertThat(AvcAccessUnit.parameters(sps.sps(), pps.pps())).containsExactly(new byte[]{
                0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1e,
                0, 0, 0, 1, 0x68, (byte) 0xce, 0x06});
    }

    @Test
    void mixedFourAndThreeByteStartCodesProduceLengthPrefixedSample() {
        byte[] data = {0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1e,
                0, 0, 1, 0x68, (byte) 0xce, 0x06,
                0, 0, 0, 1, 0x09, 0x10,
                0, 0, 1, 0x06, 0x05, 0x42,
                0, 0, 0, 1, 0x65, (byte) 0x88, (byte) 0x84};
        var unit = AvcAccessUnit.parse(data);
        assertThat(unit.hasPicture()).isTrue();
        assertThat(unit.keyframe()).isTrue();
        assertThat(unit.sps()).containsExactly(new byte[]{0x67, 0x42, 0x00, 0x1e});
        assertThat(unit.pps()).containsExactly(new byte[]{0x68, (byte) 0xce, 0x06});
        assertThat(unit.avcc()).containsExactly(new byte[]{
                0, 0, 0, 2, 0x09, 0x10,
                0, 0, 0, 3, 0x06, 0x05, 0x42,
                0, 0, 0, 3, 0x65, (byte) 0x88, (byte) 0x84});
        ByteBuffer direct = ByteBuffer.allocateDirect(unit.sampleBytes() + 5)
                .order(ByteOrder.LITTLE_ENDIAN);
        direct.position(2);
        unit.writeAvcc(direct);
        assertThat(direct.position()).isEqualTo(2 + unit.sampleBytes());
        direct.flip().position(2);
        byte[] output = new byte[unit.sampleBytes()];
        direct.get(output);
        assertThat(output).containsExactly(unit.avcc());
    }

    @Test
    void pFrameIsNotARecoveryPointAndTrailingPaddingIsIgnored() {
        var unit = AvcAccessUnit.parse(new byte[]{0, 0, 0, 1, 0x41, 0x11, 0x22,
                0, 0, 0, 1, 0, 0, 0, 0});
        assertThat(unit.hasPicture()).isTrue();
        assertThat(unit.keyframe()).isFalse();
        assertThat(unit.avcc()).containsExactly(new byte[]{0, 0, 0, 3, 0x41, 0x11, 0x22});
    }

    @Test
    void repeatedParameterSetsUseNewestValueAndDoNotEnterSample() {
        var unit = AvcAccessUnit.parse(new byte[]{0, 0, 1, 0x67, 0x42, 0x01,
                0, 0, 1, 0x67, 0x42, 0x02,
                0, 0, 1, 0x68, 0x01,
                0, 0, 1, 0x65, 0x70});
        assertThat(unit.sps()).containsExactly(new byte[]{0x67, 0x42, 0x02});
        assertThat(unit.avcc()).containsExactly(new byte[]{0, 0, 0, 2, 0x65, 0x70});
    }

    @Test
    void rejectsMalformedInputsAndMissingParameterSets() {
        assertThatThrownBy(() -> AvcAccessUnit.parse(null)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> AvcAccessUnit.parse(new byte[]{1, 2, 3}))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> AvcAccessUnit.parse(new byte[]{0, 0, 1, (byte) 0xe5, 1}))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> AvcAccessUnit.parse(new byte[]{0, 0, 1, 0, 0, 0}))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> AvcAccessUnit.parameters(new byte[]{0x67, 1}, null))
                .isInstanceOf(IllegalArgumentException.class);
        var unit = AvcAccessUnit.parse(new byte[]{0, 0, 1, 0x65, 1});
        assertThatThrownBy(() -> unit.writeAvcc(ByteBuffer.allocate(1)))
                .isInstanceOf(IllegalArgumentException.class);
    }
}
