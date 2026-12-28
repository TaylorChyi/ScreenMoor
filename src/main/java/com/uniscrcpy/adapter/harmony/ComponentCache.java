package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.io.InputStream;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.HashMap;
import java.util.Objects;

/** Installs the app's device resources in content-addressed, process-safe directories. */
final class ComponentCache {
    private static final long MAX_FILE_BYTES = 64L * 1024 * 1024;
    private static final long MAX_SET_BYTES = 80L * 1024 * 1024;
    private static final String OWNER = ".screenmoor-component-v1";
    private static final String USE_LOCK = ".in-use.lock";
    private static final Map<Path, FileChannel> HELD = new HashMap<>();

    interface Source { InputStream open() throws IOException; }
    record Part(String name, Source source, boolean executable) { }
    private record Expected(Part part, long size, String digest) { }

    private ComponentCache() { }

    static synchronized Path install(Path home, String kind, List<Part> parts, String main) throws IOException {
        Objects.requireNonNull(home);
        if (!kind.matches("[A-Za-z0-9_-]+") || parts.isEmpty() ||
                !parts.stream().map(Part::name).toList().contains(main))
            throw new IOException("invalid component set");
        Path root = home.resolve("components");
        directories(home, root, root.resolve(kind));
        Path group = root.resolve(kind);
        Path installLock = root.resolve(".install.lock");
        if (Files.isSymbolicLink(installLock)) throw new IOException("component lock is a symlink");
        try (FileChannel channel = FileChannel.open(installLock,
                StandardOpenOption.CREATE, StandardOpenOption.WRITE);
             FileLock ignored = channel.lock()) {
            List<Expected> expected = new ArrayList<>();
            MessageDigest setHash = sha256();
            long total = 0;
            for (Part part : parts) {
                if (!safeName(part.name())) throw new IOException("invalid component name");
                if (expected.stream().anyMatch(item -> item.part().name().equals(part.name())))
                    throw new IOException("duplicate component name");
                Expected item = inspect(part);
                total += item.size();
                if (total > MAX_SET_BYTES) throw new IOException("component set is too large");
                setHash.update(part.name().getBytes(java.nio.charset.StandardCharsets.UTF_8));
                setHash.update((byte) 0);
                setHash.update(item.digest().getBytes(java.nio.charset.StandardCharsets.US_ASCII));
                expected.add(item);
            }
            String version = HexFormat.of().formatHex(setHash.digest());
            Path directory = group.resolve(version);
            Path staging = group.resolve(".install-" + version);
            String manifest = manifest(expected);
            if (Files.exists(staging, LinkOption.NOFOLLOW_LINKS)) {
                if (owned(staging, manifest)) deleteOwned(staging, manifest);
                else if (Files.isDirectory(staging, LinkOption.NOFOLLOW_LINKS) && empty(staging)) Files.delete(staging);
                else throw new IOException("unrecognised interrupted component install");
            }
            if (Files.exists(directory, LinkOption.NOFOLLOW_LINKS) && !valid(directory, expected, manifest)) {
                if (!owned(directory, manifest)) throw new IOException("cached component is not owned by ScreenMoor");
                if (!deleteIfIdle(directory, manifest))
                    throw new IOException("cached component failed integrity check while another process uses it");
            }
            if (!Files.exists(directory, LinkOption.NOFOLLOW_LINKS)) {
                if (Files.getFileStore(group).getUsableSpace() < total + 16L * 1024 * 1024)
                    throw new IOException("insufficient space for device components");
                Files.createDirectory(staging);
                Files.writeString(staging.resolve(OWNER), manifest, StandardOpenOption.CREATE_NEW);
                try {
                    for (Expected item : expected) {
                        Path destination = staging.resolve(item.part().name());
                        try (InputStream in = open(item.part())) {
                            Files.copy(in, destination);
                        }
                        if (!matches(destination, item)) throw new IOException("bundled component changed during install");
                        if (item.part().executable() && !destination.toFile().setExecutable(true, true))
                            throw new IOException("cannot make component executable: " + destination);
                    }
                    Files.move(staging, directory, StandardCopyOption.ATOMIC_MOVE);
                } finally {
                    if (Files.exists(staging, LinkOption.NOFOLLOW_LINKS)) deleteOwned(staging, manifest);
                }
            }
            retain(directory);
            try { prune(group, directory); } catch (IOException ignoredPruneFailure) {
                // An unrelated or in-use old directory must never prevent this version from launching.
            }
            return directory.resolve(main);
        }
    }

    private static void directories(Path... paths) throws IOException {
        for (Path path : paths) {
            Files.createDirectories(path);
            if (!Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS))
                throw new IOException("component directory is not a regular directory: " + path);
        }
    }

    private static boolean safeName(String name) {
        return name.matches("[A-Za-z0-9._-]+") && !name.startsWith(".");
    }

    private static boolean empty(Path directory) throws IOException {
        try (var stream = Files.list(directory)) { return stream.findAny().isEmpty(); }
    }

    private static String manifest(List<Expected> expected) {
        StringBuilder result = new StringBuilder("ScreenMoor device component cache v1\n");
        for (Expected item : expected)
            result.append(item.part().name()).append(' ').append(item.size()).append(' ')
                    .append(item.digest()).append('\n');
        return result.toString();
    }

    private static boolean owned(Path directory, String manifest) throws IOException {
        Path marker = directory.resolve(OWNER);
        return Files.isDirectory(directory, LinkOption.NOFOLLOW_LINKS) &&
                Files.isRegularFile(marker, LinkOption.NOFOLLOW_LINKS) && Files.size(marker) < 4096 &&
                Files.readString(marker).equals(manifest);
    }

    private static boolean valid(Path directory, List<Expected> expected, String manifest) throws IOException {
        if (!owned(directory, manifest)) return false;
        for (Expected item : expected)
            if (!matches(directory.resolve(item.part().name()), item) ||
                    (item.part().executable() && !Files.isExecutable(directory.resolve(item.part().name()))))
                return false;
        return true;
    }

    private static void deleteOwned(Path directory, String manifest) throws IOException {
        if (!owned(directory, manifest)) throw new IOException("component directory is not owned by ScreenMoor");
        List<String> names = new ArrayList<>(List.of(USE_LOCK));
        for (String line : manifest.lines().skip(1).toList()) {
            String name = line.split(" ", 2)[0];
            if (!safeName(name)) throw new IOException("invalid cached component manifest");
            names.add(name);
        }
        names.add(OWNER);
        try (var stream = Files.list(directory)) {
            for (Path entry : stream.toList()) {
                if (!names.contains(entry.getFileName().toString()) ||
                        !Files.isRegularFile(entry, LinkOption.NOFOLLOW_LINKS))
                    throw new IOException("unexpected file in component cache: " + entry);
            }
        }
        for (String name : names) if (!name.equals(OWNER)) Files.deleteIfExists(directory.resolve(name));
        // Retain the ownership marker until all other content has gone. A crash can
        // then be recognised and completed on the next launch.
        Files.delete(directory.resolve(OWNER));
        Files.delete(directory);
    }

    private static boolean deleteIfIdle(Path directory, String manifest) throws IOException {
        if (HELD.containsKey(directory)) return false;
        Path lockPath = directory.resolve(USE_LOCK);
        if (Files.isSymbolicLink(lockPath)) throw new IOException("component use lock is a symlink");
        try (FileChannel channel = FileChannel.open(lockPath,
                StandardOpenOption.CREATE, StandardOpenOption.WRITE)) {
            try (FileLock lock = channel.tryLock()) {
                if (lock == null) return false;
                deleteOwned(directory, manifest);
                return true;
            } catch (OverlappingFileLockException occupied) {
                return false;
            }
        }
    }

    private static void retain(Path directory) throws IOException {
        if (HELD.containsKey(directory)) return;
        Path lockPath = directory.resolve(USE_LOCK);
        if (Files.isSymbolicLink(lockPath)) throw new IOException("component use lock is a symlink");
        FileChannel channel = FileChannel.open(lockPath, StandardOpenOption.CREATE,
                StandardOpenOption.READ, StandardOpenOption.WRITE);
        try {
            channel.lock(0, Long.MAX_VALUE, true);
            HELD.put(directory, channel);
            // The OS releases the channel's lock when this process exits. Keep the
            // channel strongly reachable for the component's full use period.
        } catch (IOException | RuntimeException e) {
            channel.close();
            throw e;
        }
    }

    /** Releases a component only after its callers have stopped using its executable or library. */
    static synchronized void release(Path component) throws IOException {
        FileChannel channel = HELD.remove(component.getParent());
        if (channel != null) channel.close();
    }

    private static void prune(Path group, Path current) throws IOException {
        List<Path> entries;
        try (var stream = Files.list(group)) {
            entries = stream.toList();
        }
        for (Path path : entries) {
            if (!path.getFileName().toString().matches("\\.install-[0-9a-f]{64}") ||
                    !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) continue;
            String interruptedManifest = readOwnedManifest(path);
            try {
                if (interruptedManifest != null) deleteOwned(path, interruptedManifest);
                else if (empty(path)) Files.delete(path);
            } catch (IOException unknownContents) {
                // An unexpected file may be a user's only copy. Preserve that directory.
            }
        }
        List<Path> versions = entries.stream()
                    .filter(path -> path.getFileName().toString().matches("[0-9a-f]{64}"))
                    .filter(path -> Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS))
                    .sorted(Comparator.comparingLong(ComponentCache::modified).reversed()).toList();
        int retained = 0;
        for (Path path : versions) {
            if (path.equals(current) || retained++ < 1) continue;
            String oldManifest = readOwnedManifest(path);
            if (oldManifest != null) deleteIfIdle(path, oldManifest);
        }
    }

    private static long modified(Path path) {
        try { return Files.getLastModifiedTime(path, LinkOption.NOFOLLOW_LINKS).toMillis(); }
        catch (IOException e) { return Long.MAX_VALUE; }
    }

    private static String readOwnedManifest(Path path) throws IOException {
        Path marker = path.resolve(OWNER);
        if (!Files.isRegularFile(marker, LinkOption.NOFOLLOW_LINKS) || Files.size(marker) > 4096) return null;
        String contents = Files.readString(marker);
        if (!contents.startsWith("ScreenMoor device component cache v1\n")) return null;
        return contents;
    }

    private static InputStream open(Part part) throws IOException {
        InputStream in = part.source().open();
        if (in == null) throw new IOException("bundled component missing: " + part.name());
        return in;
    }

    private static Expected inspect(Part part) throws IOException {
        MessageDigest digest = sha256();
        long size = 0;
        byte[] buffer = new byte[64 * 1024];
        try (InputStream in = open(part)) {
            int count;
            while ((count = in.read(buffer)) != -1) {
                size += count;
                if (size > MAX_FILE_BYTES) throw new IOException("bundled component is too large: " + part.name());
                digest.update(buffer, 0, count);
            }
        }
        if (size == 0) throw new IOException("bundled component is empty: " + part.name());
        return new Expected(part, size, HexFormat.of().formatHex(digest.digest()));
    }

    private static boolean matches(Path file, Expected item) throws IOException {
        if (!Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS) || Files.size(file) != item.size()) return false;
        MessageDigest digest = sha256();
        byte[] buffer = new byte[64 * 1024];
        try (InputStream in = Files.newInputStream(file, LinkOption.NOFOLLOW_LINKS)) {
            int count;
            while ((count = in.read(buffer)) != -1) digest.update(buffer, 0, count);
        }
        return item.digest().equals(HexFormat.of().formatHex(digest.digest()));
    }

    private static MessageDigest sha256() {
        try { return MessageDigest.getInstance("SHA-256"); }
        catch (NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }
}
