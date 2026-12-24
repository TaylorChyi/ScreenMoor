package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.*;
import java.nio.charset.StandardCharsets;
import java.util.*;

/** Read-only, single-storage MTP. The owner serialises complete transactions. */
final class MtpDevice implements AutoCloseable {
    interface Transport extends AutoCloseable {
        void send(byte[] packet, int timeoutMs) throws IOException;
        int receive(byte[] buffer, int timeoutMs) throws IOException;
        @Override void close();
    }

    // Reclaim only ScreenMoor's own session after a process restart or a lost
    // CloseSession response. Never take over an anonymous or foreign session.
    static final int SESSION = 0x01234015;
    static final int BLOCK = 2 * 1024 * 1024;
    private static final int INFO = 0x1001, OPEN = 0x1002, CLOSE = 0x1003, STORAGE = 0x1004;
    private static final int PROPERTIES = 0x9805, PARTIAL = 0x101b, PARTIAL64 = 0x95c1;
    private static final int MAX_DATA = 4 * 1024 * 1024;
    private final Transport usb;
    private final byte[] buffer = new byte[256 * 1024];
    private int transaction, storage;
    private boolean extended, owned, closed;
    private record Packet(int type, int code, ByteBuffer bytes) {}
    private static ByteBuffer little(byte[] bytes) { return ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN); }
    private static void require(boolean valid) throws IOException {
        if (!valid) throw new IOException("MTP 数据不完整或设备不支持");
    }

    MtpDevice(Transport usb) throws IOException {
        this.usb = usb;
        try {
            ByteBuffer info = exchange(INFO);
            info.position(8);
            skip(info, Byte.toUnsignedInt(info.get()) * 2 + 2);
            int count = info.getInt();
            require(count > 0 && count <= info.remaining() / 2);
            Set<Integer> commands = new HashSet<>();
            for (int i = 0; i < count; i++) commands.add(Short.toUnsignedInt(info.getShort()));
            require(commands.containsAll(List.of(OPEN, CLOSE, STORAGE, PROPERTIES, PARTIAL)));
            extended = commands.contains(PARTIAL64);
            transaction = 0; // DeviceInfo and OpenSession are outside a session.
            exchange(OPEN, SESSION);
            owned = true;
            ByteBuffer ids = exchange(STORAGE);
            require(ids.getInt() == 1);
            storage = ids.getInt();
        } catch (IOException | RuntimeException e) {
            close();
            throw new IOException("无法建立手机文件连接", e);
        }
    }

    private Packet receive(int id, long deadline) throws IOException {
        ByteBuffer result = null;
        int type = 0, code = 0;
        for (int packets = 0; packets < 256; packets++) {
            long left = deadline - System.nanoTime();
            require(left > 0);
            int n = usb.receive(buffer, Math.max(1, (int)(left / 1_000_000)));
            if (n == 0) continue; // optional USB zero-length terminator
            require(n > 0 && n <= buffer.length);
            ByteBuffer bytes = little(buffer).limit(n);
            if (result == null) {
                require(n >= 12);
                int length = bytes.getInt();
                type = Short.toUnsignedInt(bytes.getShort());
                code = Short.toUnsignedInt(bytes.getShort());
                require(bytes.getInt() == id && length >= 12 && (type == 2 || type == 3)
                        && length <= (type == 2 ? MAX_DATA + 12 : 32));
                result = little(new byte[length - 12]);
            }
            require(bytes.remaining() <= result.remaining());
            result.put(bytes);
            if (!result.hasRemaining()) return new Packet(type, code, result.flip());
        }
        throw new IOException("MTP 返回片段过多");
    }

    private ByteBuffer exchange(int operation, int... parameters) throws IOException {
        int id = transaction++;
        ByteBuffer message = little(new byte[12 + parameters.length * 4]);
        message.putInt(message.capacity()).putShort((short)1).putShort((short)operation).putInt(id);
        for (int value : parameters) message.putInt(value);
        int timeout = operation == CLOSE ? 100 : 1500;
        long deadline = System.nanoTime() + timeout * 1_000_000L;
        usb.send(message.array(), timeout);
        Packet reply = receive(id, deadline);
        ByteBuffer data = null;
        if (reply.type == 2) {
            require(reply.code == operation);
            data = reply.bytes;
            reply = receive(id, deadline);
        }
        require(reply.type == 3);
        if (operation == OPEN && reply.code == 0x201e) {
            require(reply.bytes.remaining() == 4 && reply.bytes.getInt() == SESSION);
        } else require(reply.code == 0x2001);
        if (operation != OPEN && operation != CLOSE) require(data != null);
        return data;
    }

    private static void skip(ByteBuffer b, int length) throws IOException {
        require(length >= 0 && length <= b.remaining());
        b.position(b.position() + length);
    }

    private static String string(ByteBuffer b) throws IOException {
        int n = Byte.toUnsignedInt(b.get());
        if (n == 0) return "";
        int first = b.position();
        skip(b, n * 2);
        require(b.getShort(b.position() - 2) == 0);
        return StandardCharsets.UTF_16LE.newDecoder().decode(b.slice(first, n * 2 - 2)).toString();
    }

    // GetObjectPropList supplies a whole folder in one transaction, including
    // 64-bit ObjectSize. GetObjectInfo alone truncates large sizes on some phones.
    private static final class Properties {
        Integer storage, format, parent;
        String name;
        long size = -1;
        void add(int key, int type, ByteBuffer b) throws IOException {
            switch (key) {
                case 0xdc01 -> { require(type == 6 && storage == null); storage = b.getInt(); }
                case 0xdc02 -> { require(type == 4 && format == null); format = Short.toUnsignedInt(b.getShort()); }
                case 0xdc04 -> { require(type == 8 && size == -1); size = b.getLong(); require(size >= 0); }
                case 0xdc07 -> { require(type == 0xffff && name == null); name = string(b); }
                case 0xdc0b -> { require(type == 6 && parent == null); parent = b.getInt(); }
                default -> {
                    if (type == 0xffff) skip(b, Byte.toUnsignedInt(b.get()) * 2);
                    else { require(type >= 1 && type <= 10); skip(b, 1 << ((type - 1) / 2)); }
                }
            }
        }
    }
    private record Item(int handle, int parent, PhoneFiles.Entry entry) {}
    private Map<Integer, Item> properties(int handle, int depth) throws IOException {
        ByteBuffer b = exchange(PROPERTIES, handle, 0, -1, 0, depth);
        try {
            int n = b.getInt();
            require(n >= 0 && n <= b.remaining() / 9);
            Map<Integer, Properties> values = new LinkedHashMap<>();
            for (int i = 0; i < n; i++) {
                int object = b.getInt();
                require(object != 0 && object != -1);
                Properties p = values.computeIfAbsent(object, ignored -> new Properties());
                require(values.size() <= 8192);
                p.add(Short.toUnsignedInt(b.getShort()), Short.toUnsignedInt(b.getShort()), b);
            }
            require(!b.hasRemaining());
            Map<Integer, Item> items = new LinkedHashMap<>();
            for (var row : values.entrySet()) {
                var p = row.getValue();
                require(p.storage != null && p.storage == storage && p.parent != null && p.name != null
                        && !p.name.isEmpty() && !p.name.contains("/") && p.name.indexOf(0) < 0
                        && !p.name.contains("\n") && !p.name.contains("\r") && p.format != null && p.size >= 0);
                boolean folder = p.format == 0x3001;
                items.put(row.getKey(), new Item(row.getKey(), p.parent,
                        new PhoneFiles.Entry(p.name, folder, folder ? 0 : p.size)));
            }
            return items;
        } catch (BufferUnderflowException e) { throw new IOException("MTP 文件列表不完整", e); }
    }

    private Map<String, Item> children(int parent) throws IOException {
        var results = new LinkedHashMap<String, Item>();
        for (var item : properties(parent, 1).values()) {
            if (item.handle == parent || item.entry.name().startsWith(".")) continue;
            require(item.parent == parent || (parent == -1 && item.parent == 0));
            require(results.put(item.entry.name(), item) == null);
        }
        return results;
    }

    // Only reuse a handle after checking its full ancestry. A moved/reused
    // handle must never turn a seek into a read of a different file.
    private List<Item> lastPath = List.of();
    private Item resolve(String relative, boolean folder) throws IOException {
        String[] components = relative.split("/", -1);
        require(components.length > 0 && components.length <= 32);
        var path = new ArrayList<Item>();
        int parent = -1;
        for (int i = 0; i < components.length; i++) {
            String name = components[i];
            require(!name.isEmpty() && !name.startsWith("."));
            Item old = i < lastPath.size() ? lastPath.get(i) : null;
            Item item = null;
            if (old != null && old.entry.name().equals(name) && (old.parent == parent || parent == -1)) {
                item = properties(old.handle, 0).get(old.handle);
                require(old.equals(item));
            }
            if (item == null) item = children(parent).get(name);
            require(item != null && item.entry.directory() == (folder || i < components.length - 1));
            path.add(item);
            parent = item.handle;
        }
        lastPath = path;
        return path.getLast();
    }

    List<PhoneFiles.Entry> list(String relative) throws IOException {
        int parent = resolve(relative, true).handle;
        return children(parent).values().stream().map(Item::entry).toList();
    }

    int file(String relative, long size) throws IOException {
        Item item = resolve(relative, false);
        require(item.entry.size() == size);
        return item.handle;
    }

    boolean supports(long offset, long count) {
        return offset >= 0 && count > 0 && count <= Long.MAX_VALUE - offset
                && (extended || offset + count <= 0x1_0000_0000L);
    }

    byte[] read(int handle, long offset, int count) throws IOException {
        require(count <= BLOCK && supports(offset, count));
        ByteBuffer bytes = offset + count <= 0x1_0000_0000L
                ? exchange(PARTIAL, handle, (int)offset, count)
                : exchange(PARTIAL64, handle, (int)offset, (int)(offset >>> 32), count);
        require(bytes.remaining() == count);
        return bytes.array();
    }

    @Override public void close() {
        if (closed) return;
        closed = true;
        // Some HarmonyOS versions leave the protocol session open without
        // acknowledging CloseSession. Never reset a composite USB device.
        try { if (owned) exchange(CLOSE); }
        catch (IOException ignored) { /* release the interface even without an acknowledgement */ }
        finally { usb.close(); }
    }
}
