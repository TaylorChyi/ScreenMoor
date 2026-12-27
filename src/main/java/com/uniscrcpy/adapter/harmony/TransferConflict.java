package com.uniscrcpy.adapter.harmony;

import java.io.IOException;

/** Only an existing destination permits a retry under another name. */
public final class TransferConflict extends IOException {
    public TransferConflict(String message) { super(message); }
}
