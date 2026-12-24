package com.uniscrcpy.pura;

import com.uniscrcpy.util.Platform;
import java.io.*;
import java.net.*;
import java.nio.ByteBuffer;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.concurrent.*;
import java.util.function.Function;

/** Local desktop handoff. Only a fixed set of window operations, no paths or phone commands. */
final class LocalWindow implements AutoCloseable {
    enum Action { STATUS, SHOW, START, STOP, SYNC, ACTIVITY }
    private static final Path DIR = Platform.userHomeDir().resolve("ipc");
    private static final Path SOCKET = DIR.resolve("window.sock");
    private static final UnixDomainSocketAddress ADDRESS = UnixDomainSocketAddress.of(SOCKET);
    private final FileChannel lease;
    private final FileLock lock;
    private final ServerSocketChannel server;

    LocalWindow(Function<Action,String> handler) throws IOException {
        Files.createDirectories(DIR, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
        if (!Files.isDirectory(DIR, LinkOption.NOFOLLOW_LINKS)) throw new IOException("无效的本机通信目录");
        lease = FileChannel.open(DIR.resolve("window.lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE,
                LinkOption.NOFOLLOW_LINKS);
        lock = lease.tryLock();
        if (lock == null) {
            lease.close();
            throw new IOException("ScreenMoor 已启动");
        }
        Files.deleteIfExists(SOCKET);
        server = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
        server.bind(ADDRESS);
        Thread.startVirtualThread(() -> {
            while (server.isOpen()) {
                try {
                    var peer = server.accept();
                    Thread.startVirtualThread(() -> respond(peer, handler));
                } catch (IOException e) {
                    break;
                }
            }
        });
    }

    private static void respond(SocketChannel peer, Function<Action,String> handler) {
        var timeout = CompletableFuture.delayedExecutor(6, TimeUnit.SECONDS);
        timeout.execute(() -> { try { peer.close(); } catch (IOException ignored) {} });
        try (peer) {
            int op = Channels.newInputStream(peer).read();
            if (op < 0 || op >= Action.values().length) return;
            var response = new CompletableFuture<String>();
            javafx.application.Platform.runLater(() -> response.complete(handler.apply(Action.values()[op])));
            Channels.newOutputStream(peer).write(response.get(5, TimeUnit.SECONDS).getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) {
            // A departing desktop client may disconnect before the FX thread runs.
        }
    }

    static String request(Action action) throws IOException {
        if (!Files.exists(SOCKET, LinkOption.NOFOLLOW_LINKS)) return "closed";
        try (var client = SocketChannel.open(StandardProtocolFamily.UNIX)) {
            client.connect(ADDRESS);
            client.write(ByteBuffer.wrap(new byte[]{(byte) action.ordinal()}));
            var result = new String(Channels.newInputStream(client).readNBytes(2048), StandardCharsets.UTF_8);
            if (result.isEmpty()) throw new IOException("窗口未响应");
            return result;
        } catch (ConnectException e) {
            return "closed";
        }
    }

    @Override public void close() throws IOException {
        try (lease; lock; server) { Files.deleteIfExists(SOCKET); }
    }
}
