package com.uniscrcpy.pura;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Tracks a physical Huawei HDC USB attachment independently of HDC serial reuse. */
public final class UsbAttachment {
    private static final Pattern VENDOR = Pattern.compile("\\\"idVendor\\\"\\s*=\\s*4817\\b");
    private static final Pattern SESSION = Pattern.compile("\\\"sessionID\\\"\\s*=\\s*([0-9A-Fa-fx]+)");
    private static final Pattern REGISTRY = Pattern.compile("\\bid 0x([0-9A-Fa-f]+)\\b");
    private static final Pattern INTERFACE = Pattern.compile("\\bclass IOUSBHostInterface\\b");
    private final Supplier<String> inventory;
    private List<String> current = List.of();
    private List<String> physical = List.of();
    private boolean started;
    private int emptyMisses;

    public UsbAttachment() { this(UsbAttachment::ioreg); }

    UsbAttachment(Supplier<String> inventory) { this.inventory = Objects.requireNonNull(inventory); }

    /** Returns true on the first sample, a USB list change or a new physical attachment. */
    public boolean changed(List<String> usb) {
        Objects.requireNonNull(usb);
        List<String> observed = physicalTokens(inventory.get());
        // Missing/failed ioreg samples do not prove an attachment changed.
        boolean known = observed != null;
        boolean physicalChanged = known && !observed.equals(physical);
        List<String> next = List.copyOf(usb);
        if (known && observed.isEmpty()) {
            next = List.of();
            emptyMisses = 0;
        } else if (next.isEmpty() && !current.isEmpty() && known && !physicalChanged && !observed.isEmpty()
                && emptyMisses++ == 0) {
            next = current; // one HDC-only miss while the same physical USB device remains
        } else if (!next.isEmpty()) {
            emptyMisses = 0;
        }
        boolean changed = !started || physicalChanged || !next.equals(current);
        current = next;
        if (known) physical = observed;
        started = true;
        return changed;
    }

    public List<String> current() { return current; }

    /** Opaque digests only; neither full ioreg output nor raw hardware identifiers survive. */
    static List<String> physicalTokens(String dump) {
        if (dump == null) return null;
        List<String> result = new ArrayList<>();
        for (String block : dump.split("(?m)(?=^\\+-o )")) {
            if (!block.startsWith("+-o ") || !VENDOR.matcher(block).find() || !hasHdcInterface(block)) continue;
            Matcher session = SESSION.matcher(block);
            Matcher registry = REGISTRY.matcher(block);
            String id = session.find() ? session.group(1) : registry.find() ? registry.group(1) : null;
            if (id != null) result.add(digest(id));
        }
        return result.stream().distinct().sorted().toList();
    }

    private static boolean hasHdcInterface(String device) {
        // ioreg -r -c IOUSBHostDevice includes child interfaces. Require all
        // three descriptor fields on the same interface, not mixed across MTP/ADB.
        for (String entry : device.split("(?m)(?=^[| ]*\\+-o )")) {
            if (!INTERFACE.matcher(entry).find()) continue;
            if (property(entry, "bInterfaceClass", 255)
                    && property(entry, "bInterfaceSubClass", 80)
                    && property(entry, "bInterfaceProtocol", 1)) return true;
        }
        return false;
    }

    private static boolean property(String entry, String key, int expected) {
        Matcher match = Pattern.compile("(?m)^[| \\t]*\\\"" + key + "\\\"\\s*=\\s*(0x[0-9A-Fa-f]+|[0-9]+)\\b")
                .matcher(entry);
        if (!match.find()) return false;
        try { return Integer.decode(match.group(1)) == expected; }
        catch (NumberFormatException ignored) { return false; }
    }

    private static String digest(String id) {
        try {
            byte[] bytes = MessageDigest.getInstance("SHA-256").digest(id.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(bytes, 0, 16);
        } catch (NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }

    private static String ioreg() {
        Process process = null;
        try {
            process = new ProcessBuilder("/usr/sbin/ioreg", "-d", "2", "-l", "-w0", "-r", "-c",
                    "IOUSBHostDevice").redirectErrorStream(true).start();
            Process child = process;
            FutureTask<byte[]> read = new FutureTask<>(() -> child.getInputStream().readNBytes(1_000_001));
            Thread.startVirtualThread(read);
            if (!process.waitFor(3, TimeUnit.SECONDS) || process.exitValue() != 0) return null;
            byte[] data = read.get(1, TimeUnit.SECONDS);
            return data.length > 1_000_000 ? null : new String(data, StandardCharsets.UTF_8);
        } catch (Exception e) {
            if (e instanceof InterruptedException) Thread.currentThread().interrupt();
            return null;
        } finally {
            if (process != null && process.isAlive()) process.destroyForcibly();
        }
    }
}
