package com.uniscrcpy.adapter.harmony;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import java.io.IOException;
import java.nio.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;

import static org.junit.jupiter.api.Assertions.*;

class MtpDeviceTest {
    static final long EDGE = 1L << 32, SIZE = EDGE + 321;
    @TempDir Path tmp;

    static ByteBuffer le(int capacity) { return ByteBuffer.allocate(capacity).order(ByteOrder.LITTLE_ENDIAN); }
    static byte[] packet(int kind, int code, int id, byte[] payload) {
        int n = 12 + payload.length;
        return le(n).putInt(n).putShort((short)kind).putShort((short)code).putInt(id).put(payload).array();
    }

    // Exercise command framing, interrupted sessions, and data split across bulk reads.
    private static final class Phone implements MtpDevice.Transport {
        final Queue<byte[]> pending = new ArrayDeque<>();
        final CountDownLatch released = new CountDownLatch(1);
        int session, closeCount, releaseCount, partialCount, lastOp;
        int[] lastParams;
        boolean extended, noAck, wrongID, shortRead, moved;
        String name = "录像.mp4";

        @Override public void send(byte[] message, int timeout) {
            var b = ByteBuffer.wrap(message).order(ByteOrder.LITTLE_ENDIAN);
            assertEquals(message.length, b.getInt());
            assertEquals(1, b.getShort());
            int op = Short.toUnsignedInt(b.getShort()), tx = b.getInt();
            int[] args = new int[b.remaining()/4];
            for (int i=0; i<args.length; i++) args[i] = b.getInt();
            int code = 0x2001;
            byte[] data = null, response = new byte[0];
            switch (op) {
                case 0x1001 -> {
                    int[] ops = {0x1002, 0x1003, 0x1004, 0x9805, 0x101b, extended ? 0x95c1 : 0x1008};
                    var info = le(15 + ops.length*2);
                    info.position(11).putInt(ops.length);
                    for (int x : ops) info.putShort((short)x);
                    data = info.array();
                }
                case 0x1002 -> {
                    assertEquals(0, tx);
                    assertArrayEquals(new int[]{MtpDevice.SESSION},args);
                    if (session != 0) { code = 0x201e; response = le(4).putInt(session).array(); }
                }
                case 0x1003 -> {
                    closeCount++;
                    assertTrue(timeout > 0 && timeout <= 150);
                    if (noAck) return;
                }
                case 0x1004 -> data = le(8).putInt(1).putInt(123).array();
                case 0x9805 -> {
                    assertArrayEquals(new int[]{args[0],0,-1,0,args[4]},args);
                    boolean root = args[0] == -1;
                    var props = le(1024).putInt(0);
                    if (root || args[0] == 4) add(props,4,0,"Download",0,true);
                    if (!root && (args[0] == 9 || args[4] == 1)) add(props,9,moved ? 12 : 4,name,SIZE,false);
                    data = Arrays.copyOf(props.array(),props.position());
                }
                case 0x101b, 0x95c1 -> {
                    lastParams=args;lastOp=op;partialCount++;
                    data = new byte[]{65,0,66,67};
                    if (shortRead) data = Arrays.copyOf(data,3);
                }
                default -> fail("unexpected command");
            }
            if (data != null) {
                byte[] raw=packet(2,op,tx,data);
                pending.add(Arrays.copyOfRange(raw,0,13));
                pending.add(Arrays.copyOfRange(raw,13,raw.length));
            }
            pending.add(packet(3,code,wrongID ? tx+1 : tx,response));
        }
        void add(ByteBuffer b,int id,int parent,String name,long size,boolean dir) {
            b.putInt(0,b.getInt(0)+5);
            b.putInt(id).putShort((short)0xdc01).putShort((short)6).putInt(123);
            b.putInt(id).putShort((short)0xdc02).putShort((short)4).putShort((short)(dir ? 0x3001 : 0x3000));
            b.putInt(id).putShort((short)0xdc04).putShort((short)8).putLong(size);
            b.putInt(id).putShort((short)0xdc07).putShort((short)0xffff).put((byte)(name.length()+1))
                    .put(name.getBytes(StandardCharsets.UTF_16LE)).putShort((short)0);
            b.putInt(id).putShort((short)0xdc0b).putShort((short)6).putInt(parent);
        }
        @Override public int receive(byte[] target,int timeout) throws IOException {
            byte[] next=pending.poll();
            if(next==null)throw new IOException("timeout");
            System.arraycopy(next,0,target,0,next.length);
            return next.length;
        }
        @Override public void close(){releaseCount++;released.countDown();}
    }

    @Test void standardReadNeverWrapsOnOrAcrossFourGiB() throws IOException {
        Phone p = new Phone();
        try(var d = new MtpDevice(p)){
            assertEquals(List.of(new PhoneFiles.Entry(p.name,false,SIZE)),d.list("Download"));
            int handle = d.file("Download/"+p.name,SIZE);
            assertArrayEquals(new byte[]{65,0,66,67},d.read(handle,EDGE-4,4));
            assertEquals(0x101b,p.lastOp);
            assertArrayEquals(new int[]{9,-4,4},p.lastParams);
            for(long off:new long[]{-1,EDGE-3,EDGE,Long.MAX_VALUE})
                assertThrows(IOException.class,()->d.read(handle,off,4));
            assertEquals(1,p.partialCount);
        }
    }

    @Test void extendedReadEncodesBothHalvesAndRejectsShortPackets() throws IOException {
        Phone p = new Phone();p.extended=true;
        try(var d = new MtpDevice(p)){
            d.read(9,EDGE+103,4);
            assertEquals(0x95c1,p.lastOp);
            assertArrayEquals(new int[]{9,103,1,4},p.lastParams);
            p.shortRead=true;
            assertThrows(IOException.class,()->d.read(9,EDGE-1,4));
            assertThrows(IOException.class,()->d.read(9,Long.MAX_VALUE,4));
        }
    }

    @Test void invalidRepliesAndForeignSessionsReleaseOnlyOurInterface() {
        Phone other=new Phone();other.session=888;
        Phone corrupt=new Phone();corrupt.wrongID=true;
        for (var p:List.of(other,corrupt)) {
            assertThrows(IOException.class,()->new MtpDevice(p));
            assertEquals(0,p.closeCount);
            assertEquals(1,p.releaseCount);
        }
    }

    @Test void checksSizeAndParentsAndDoesNotFollowAReusedHandle() throws IOException {
        var p=new Phone();
        try(var d=new MtpDevice(p)){
            assertThrows(IOException.class,()->d.file("Download/"+p.name,SIZE+1));
            d.file("Download/"+p.name,SIZE);
            p.moved=true;
            assertThrows(IOException.class,()->d.file("Download/"+p.name,SIZE));
            assertThrows(IOException.class,()->d.list("../Download"));
        }
    }

    @Test void missingAckAndIdleReleaseAllowAnotherReadWithoutReplug() throws Exception {
        var first=new Phone();first.noAck=true;
        var second=new Phone();second.session=MtpDevice.SESSION;
        var connections=new ArrayDeque<>(List.of(first,second));
        var access=new MtpAccess((lib,s)->new MtpDevice(connections.remove()),30);
        var hdc=new HdcClient(tmp.resolve("hdc"));
        assertNotNull(access.attempt(hdc,"demo",d->d.list("Download")));
        assertTrue(first.released.await(2,TimeUnit.SECONDS));
        assertEquals(1,first.closeCount);
        assertNotNull(access.attempt(hdc,"demo",d->d.list("Download")));
        access.release(); access.release();
        assertEquals(1,second.releaseCount);
        assertEquals(1,second.closeCount);
    }

    @Test void folderMismatchAndStaleRangesDoNotLeakMtpData() throws IOException {
        var phone = new Phone();
        var access = new MtpAccess((library, serial) -> new MtpDevice(phone), 4000);
        String version = SIZE + "|42|mtime|ctime";
        var hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                case "$4" in
                    *"wc -c"*) echo 2 ;;
                    *"PURA_FOLDER_DONE"*) printf 'a|-rw-r--r--|9\\nb|-rw-r--r--|11\\nPURA_FOLDER_DONE\\n' ;;
                    *"stat -c"*) echo '%s' ;;
                    *) exit 1 ;;
                esac
                """.formatted(version));
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo", access);
        String folder = PhoneFiles.ROOT + "/Download", remote = folder + "/" + phone.name;
        Path local = tmp.resolve("block");
        try {
            assertEquals(List.of("a","b"), files.list(folder).stream().map(PhoneFiles.Entry::name).toList());
            assertThrows(IOException.class, () -> files.readRange(remote, version + "changed", 4, 4, local));
            assertFalse(Files.exists(local));
            files.readRange(remote, version, 4, 4, local);
            assertArrayEquals(new byte[]{65,0,66,67}, Files.readAllBytes(local));
            assertThrows(FileAlreadyExistsException.class, () -> files.readRange(remote, version, 4, 4, local));
            assertArrayEquals(new byte[]{65,0,66,67}, Files.readAllBytes(local));
        } finally { access.release(); }
    }

    @Test void anotherAppUsingMtpLeavesHdcAvailableWithoutRepeatedOpens() throws IOException {
        var phone = new Phone();
        phone.session = 987;
        var access = new MtpAccess((library, serial) -> new MtpDevice(phone), 4000);
        var hdc = Files.writeString(tmp.resolve("hdc"), """
                #!/bin/sh
                echo 'test|-rw-r--r--|4'
                echo PURA_FOLDER_DONE
                """);
        assertTrue(hdc.toFile().setExecutable(true, true));
        var files = new PhoneFiles(new HdcClient(hdc), "demo", access);
        for (int i = 0; i < 10; i++) {
            assertEquals(List.of(new PhoneFiles.Entry("test", false, 4)), files.list(PhoneFiles.ROOT + "/Download"));
        }
        assertEquals(1, phone.releaseCount);
        assertEquals(0, phone.closeCount);
        access.release();
    }
}
