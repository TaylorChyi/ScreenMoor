package com.uniscrcpy.ui;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class MirrorWindowTextDraftTest {
    @Test
    void sendingPreservesLaterTypingAndFailureKeepsDraft() {
        assertThat(MirrorWindow.remainingDraftAfterSend("hello world", "hello", true))
                .isEqualTo(" world");
        assertThat(MirrorWindow.remainingDraftAfterSend("edited hello", "hello", true))
                .isEqualTo("edited hello");
        assertThat(MirrorWindow.remainingDraftAfterSend("hello", "hello", false))
                .isEqualTo("hello");
    }
}
