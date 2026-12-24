package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.lang.foreign.*;
import java.lang.invoke.MethodHandle;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;

/** One USB MTP interface, selected by the exact HDC serial. No detach or reset. */
final class MtpUsb implements MtpDevice.Transport {
    private static final ValueLayout.OfInt I = ValueLayout.JAVA_INT;
    private static final ValueLayout.OfLong L = ValueLayout.JAVA_LONG;
    private static final AddressLayout P = ValueLayout.ADDRESS;
    private static final ValueLayout.OfByte B = ValueLayout.JAVA_BYTE;
    private final Arena arena;
    private final SymbolLookup symbols;
    private final Linker linker = Linker.nativeLinker();
    private MemorySegment context = MemorySegment.NULL;
    private final MethodHandle bulk;
    private final MemorySegment handle;
    private final int number, input, output;
    private boolean closed;

    private MtpUsb(Path library, String serial) throws IOException {
        if (!System.getProperty("os.name", "").equals("Mac OS X") || !System.getProperty("os.arch", "").equals("aarch64"))
            throw new IOException("MTP USB 仅支持 Apple Silicon Mac");
        if (serial == null || !serial.matches("[A-Za-z0-9.:_-]+")) throw new IOException("设备标识无效");
        arena = Arena.ofShared();
        try {
            symbols = SymbolLookup.libraryLookup(library.toAbsolutePath().normalize(), arena);
            MemorySegment ctx = arena.allocate(P);
            check(call("libusb_init", FunctionDescriptor.of(I, P), ctx));
            context = ctx.get(P, 0);
            bulk = linker.downcallHandle(symbols.find("libusb_bulk_transfer").orElseThrow(),
                    FunctionDescriptor.of(I, P, I, P, I, P, I));
            MemorySegment list = arena.allocate(P);
            int selected = 0;
            MemorySegment candidate = MemorySegment.NULL;
            int iface = -1, in = -1, out = -1;
            MemorySegment h = MemorySegment.NULL;
            boolean claimed = false;
            try {
                long count = call("libusb_get_device_list", FunctionDescriptor.of(L, P, P), context, list);
                if (count < 0) throw failure("枚举设备失败", (int) count);
                MemorySegment devices = list.get(P, 0).reinterpret(count * P.byteSize());
                try {
                    for (long j = 0; j < count; j++) {
                        MemorySegment dev = devices.get(P, j * P.byteSize());
                        MemorySegment desc = arena.allocate(18);
                        if (call("libusb_get_device_descriptor", FunctionDescriptor.of(I, P, P), dev, desc) != 0) continue;
                        int vendor = Short.toUnsignedInt(desc.get(ValueLayout.JAVA_SHORT_UNALIGNED, 8));
                        if (vendor != 0x12d1) continue;
                        MemorySegment active = arena.allocate(P);
                        if (call("libusb_get_active_config_descriptor", FunctionDescriptor.of(I, P, P), dev, active) != 0) continue;
                        try {
                            MemorySegment cfg = active.get(P, 0).reinterpret(40);
                            int n = Byte.toUnsignedInt(cfg.get(B, 4));
                            MemorySegment interfaces = cfg.get(P, 16).reinterpret(n * 16L);
                            int found = -1, foundIn = -1, foundOut = -1;
                            boolean hdc = false;
                            for (int k = 0; k < n; k++) {
                                MemorySegment it = interfaces.asSlice(k * 16L, 16);
                                int alts = it.get(I, 8);
                                MemorySegment settings = it.get(P, 0).reinterpret(alts * 40L);
                                for (int a = 0; a < alts; a++) {
                                    MemorySegment alt = settings.asSlice(a * 40L, 40);
                                    int clazz = Byte.toUnsignedInt(alt.get(B, 5));
                                    int sub = Byte.toUnsignedInt(alt.get(B, 6));
                                    int proto = Byte.toUnsignedInt(alt.get(B, 7));
                                    if (clazz == 255 && sub == 80 && proto == 1) hdc = true;
                                    if (clazz != 6 || sub != 1 || proto != 1 || a != 0) continue;
                                    int endpoints = Byte.toUnsignedInt(alt.get(B, 4));
                                    MemorySegment eps = alt.get(P, 16).reinterpret(endpoints * 32L);
                                    int eIn = -1, eOut = -1;
                                    for (int e = 0; e < endpoints; e++) {
                                        MemorySegment ep = eps.asSlice(e * 32L, 32);
                                        int address = Byte.toUnsignedInt(ep.get(B, 2));
                                        if ((ep.get(B, 3) & 3) != 2) continue;
                                        if ((address & 0x80) != 0) eIn = address;
                                        else eOut = address;
                                    }
                                    if (eIn >= 0 && eOut >= 0) {
                                        found = Byte.toUnsignedInt(alt.get(B, 2)); foundIn = eIn; foundOut = eOut;
                                    }
                                }
                            }
                            if (!hdc || found < 0) continue;
                            MemorySegment opened = arena.allocate(P);
                            if (call("libusb_open", FunctionDescriptor.of(I, P, P), dev, opened) != 0) continue;
                            MemorySegment current = opened.get(P, 0);
                            try {
                                int index = Byte.toUnsignedInt(desc.get(B, 16));
                                if (index == 0) continue;
                                MemorySegment serialBytes = arena.allocate(256);
                                int serialLength = call("libusb_get_string_descriptor_ascii", FunctionDescriptor.of(I, P, I, P, I),
                                        current, index, serialBytes, 256);
                                if (serialLength <= 0) continue;
                                String deviceSerial = new String(serialBytes.asSlice(0, serialLength).toArray(B), StandardCharsets.US_ASCII);
                                if (!serial.equals(deviceSerial)) continue;
                                selected++;
                                if (selected == 1) {
                                    candidate = dev; iface = found; in = foundIn; out = foundOut;
                                }
                            } finally { call("libusb_close", FunctionDescriptor.ofVoid(P), current); }
                        } finally { call("libusb_free_config_descriptor", FunctionDescriptor.ofVoid(P), active.get(P, 0)); }
                    }
                    if (selected != 1) throw new IOException("需要且仅允许一台序列号匹配、同时提供 HDC 与 MTP 接口的华为 USB 设备");
                    MemorySegment opened = arena.allocate(P);
                    check(call("libusb_open", FunctionDescriptor.of(I, P, P), candidate, opened));
                    h = opened.get(P, 0);
                    check(call("libusb_claim_interface", FunctionDescriptor.of(I, P, I), h, iface));
                    claimed = true;
                } finally { call("libusb_free_device_list", FunctionDescriptor.ofVoid(P, I), list.get(P, 0), 1); }
            } catch (Throwable error) {
                if (!h.equals(MemorySegment.NULL)) {
                    if (claimed) call("libusb_release_interface", FunctionDescriptor.of(I, P, I), h, iface);
                    call("libusb_close", FunctionDescriptor.ofVoid(P), h);
                }
                throw error;
            }
            handle = h; number = iface; input = in; output = out;
        } catch (Throwable error) {
            try {
                if (context != null && !context.equals(MemorySegment.NULL))
                    call("libusb_exit", FunctionDescriptor.ofVoid(P), context);
            } catch (Throwable ignored) { }
            arena.close();
            if (error instanceof IOException io) throw io;
            throw new IOException("MTP USB 初始化失败", error);
        }
    }

    static MtpUsb open(Path library, String serial) throws IOException { return new MtpUsb(library, serial); }

    private int call(String name, FunctionDescriptor signature, Object... args) throws IOException {
        try {
            MethodHandle handle = linker.downcallHandle(symbols.find(name).orElseThrow(), signature);
            Object value = handle.invokeWithArguments(args);
            return value instanceof Number n ? n.intValue() : 0;
        } catch (Throwable error) { throw new IOException("MTP USB 调用失败", error); }
    }
    private void check(int result) throws IOException { if (result < 0) throw failure("MTP USB 操作失败", result); }
    private IOException failure(String message, int code) { return new IOException(message + " (" + code + ")"); }

    private int transfer(int endpoint, MemorySegment data, int length, MemorySegment done, int timeout) throws IOException {
        try { return (int) bulk.invokeExact(handle, endpoint, data, length, done, timeout); }
        catch (Throwable error) { throw new IOException("MTP USB 传输失败", error); }
    }

    @Override public synchronized void send(byte[] packet, int timeoutMs) throws IOException {
        if (closed || packet == null || timeoutMs <= 0) throw new IOException("MTP USB 连接已关闭或参数无效");
        try (Arena temp = Arena.ofConfined()) {
            MemorySegment data = temp.allocate(packet.length);
            data.copyFrom(MemorySegment.ofArray(packet));
            MemorySegment done = temp.allocate(I);
            check(transfer(output, data, packet.length, done, timeoutMs));
            if (done.get(I, 0) != packet.length) throw new IOException("MTP USB 发送不完整");
        }
    }

    @Override public synchronized int receive(byte[] buffer, int timeoutMs) throws IOException {
        if (closed || buffer == null || buffer.length == 0 || timeoutMs <= 0) throw new IOException("MTP USB 连接已关闭或参数无效");
        try (Arena temp = Arena.ofConfined()) {
            MemorySegment data = temp.allocate(buffer.length);
            MemorySegment done = temp.allocate(I);
            check(transfer(input, data, buffer.length, done, timeoutMs));
            int count = done.get(I, 0);
            MemorySegment.ofArray(buffer).asSlice(0, count).copyFrom(data.asSlice(0, count));
            return count;
        }
    }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        try { call("libusb_release_interface", FunctionDescriptor.of(I, P, I), handle, number); }
        catch (IOException ignored) { }
        try { call("libusb_close", FunctionDescriptor.ofVoid(P), handle); }
        catch (IOException ignored) { }
        try { call("libusb_exit", FunctionDescriptor.ofVoid(P), context); }
        catch (IOException ignored) { }
        arena.close();
    }
}
