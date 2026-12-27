package com.uniscrcpy.pura;

import com.uniscrcpy.adapter.harmony.PhoneGallery;
import com.uniscrcpy.adapter.harmony.PhoneGallery.Asset;
import tools.jackson.databind.json.JsonMapper;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/** One-way import. Receipts contain only hashes. A failed or interrupted item is retried later. */
final class PhotoSync {
    static final Path ROOT = com.uniscrcpy.util.Platform.userHomeDir().resolve("photos");
    private static final Path LIBRARY_CONFIG = Path.of(System.getProperty("user.home"), ".puralink", "photos-library.path");
    private static final long RESERVE = 1024L * 1024 * 1024;
    private static final JsonMapper JSON = JsonMapper.builder().build();

    static String key(String serial, Asset a) throws Exception {
        String id = String.join("\0",serial,a.album(),a.name(),Long.toString(a.size()),Long.toString(a.modified()));
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(id.getBytes(StandardCharsets.UTF_8)));
    }

    static final class Receipts {
        private static final java.util.regex.Pattern ROW = java.util.regex.Pattern.compile("[0-9a-f]{64} [0-9a-f]{64}");
        private final Map<String, String> originals = new HashMap<>();
        private final Set<String> hashes = new HashSet<>();
        private final Path path;
        Receipts(Path path) throws IOException {
            this.path = path;
            if (Files.exists(path,LinkOption.NOFOLLOW_LINKS)) {
                if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) throw new IOException();
                try (var lines = Files.lines(path)) {
                    lines.filter(ROW.asMatchPredicate()).forEach(line -> {
                        originals.put(line.substring(0,64), line.substring(65));
                        hashes.add(line.substring(65));
                    });
                }
            }
        }
        boolean known(String id) { return originals.containsKey(id); }
        String original(String id) { return originals.get(id); }
        boolean confirmed(String hash) { return hashes.contains(hash); }
        void record(String id, String hash) throws IOException {
            Files.writeString(path,id+" "+hash+"\n",StandardOpenOption.CREATE,StandardOpenOption.APPEND,LinkOption.NOFOLLOW_LINKS);
            originals.put(id,hash); hashes.add(hash);
        }
    }

    static Path configuredLibrary(Path config) {
        try {
            if (!Files.isRegularFile(config, LinkOption.NOFOLLOW_LINKS) || Files.size(config) > 4096) return null;
            var lines = Files.readAllLines(config, StandardCharsets.UTF_8);
            if (lines.size() != 1) return null;
            var value = lines.getFirst();
            if (value.isBlank() || !value.equals(value.strip())) return null;
            var path = Path.of(value);
            if (!path.isAbsolute() || !path.getFileName().toString().endsWith(".photoslibrary") ||
                    !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) return null;
            return path;
        } catch (IOException | RuntimeException e) {
            return null;
        }
    }

    static boolean available() {
        return configuredLibrary(LIBRARY_CONFIG) != null;
    }

    // Only suppress prompts. PhotoKit remains the authority on access.
    static boolean shouldPrompt(Path root, String serial, boolean previousImport, boolean manual) throws Exception {
        var digest = MessageDigest.getInstance("SHA-256").digest(serial.getBytes(StandardCharsets.UTF_8));
        var marker = root.resolve("photos-requested-" + HexFormat.of().formatHex(digest));
        try {
            Files.createFile(marker);
            return manual || !previousImport;
        } catch (FileAlreadyExistsException alreadyAsked) {
            return manual;
        }
    }

    // Each private directory holds at most one transfer. Never walk a tree,
    // follow links, touch old item-* directories or interfere with a live importer.
    static void reapStages(Path root, long now) {
        var name = java.util.regex.Pattern.compile("stage-v1-([1-9][0-9]{0,9})-[0-9]+");
        try (var entries = Files.newDirectoryStream(root, "stage-v1-*")) {
            for (var dir : entries) {
                var match = name.matcher(dir.getFileName().toString());
                if (!match.matches() || !Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS)
                        || ProcessHandle.of(Long.parseLong(match.group(1))).isPresent()) continue;
                try {
                    var attrs = Files.readAttributes(dir, java.nio.file.attribute.PosixFileAttributes.class,
                            LinkOption.NOFOLLOW_LINKS);
                    if (now - attrs.lastModifiedTime().toMillis() < TimeUnit.HOURS.toMillis(1)
                            || !attrs.owner().equals(Files.getOwner(root))
                            || !attrs.permissions().equals(PosixFilePermissions.fromString("rwx------"))) continue;
                    try (var files = Files.list(dir)) {
                        var content = files.limit(2).toList();
                        if (content.size() > 1) continue;
                        if (!content.isEmpty()) {
                            var file = content.getFirst();
                            if (!Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS)) continue;
                            Files.delete(file);
                        }
                    }
                    Files.delete(dir);
                } catch (IOException ignored) { /* Retry on a future scan. */ }
            }
        } catch (IOException | DirectoryIteratorException ignored) { /* Optional recovery. */ }
    }

    static String sync(PhoneGallery gallery, String serial, boolean manual, BooleanSupplier active, Consumer<String> progress,
                       Consumer<List<Asset>> indexed) throws Exception {
        var library = configuredLibrary(LIBRARY_CONFIG);
        if (library == null) return "请配置可用的系统照片图库路径：~/.puralink/photos-library.path";
        Files.createDirectories(ROOT,PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
        if (!Files.isDirectory(ROOT,LinkOption.NOFOLLOW_LINKS)) throw new IOException();
        reapStages(ROOT, System.currentTimeMillis());
        var log = new Receipts(ROOT.resolve("imported.sha256"));
        var pending = new ArrayList<Asset>();
        var all = gallery.list();
        indexed.accept(all);
        for (var a : all) if (!log.known(key(serial,a))) pending.add(a);
        if (all.isEmpty()) return "暂无可同步的本地照片或视频";
        if (!active.getAsBoolean()) return "同步已暂停";
        int added = 0, skipped = all.size() - pending.size(), failed = 0;
        try (var bridge = new Photos()) {
            bridge.send(pending.stream().map(a -> Map.of("name", a.name(), "size", a.size())).toList());
            var status = bridge.read();
            if (!status.equals("undetermined") && !status.equals("determined")) throw new IOException();
            if (!active.getAsBoolean()) return "同步已暂停";
            boolean ask = shouldPrompt(ROOT, serial, skipped > 0, manual);
            if (status.equals("undetermined")) {
                if (!ask) return pending.isEmpty() ? "无新增" : "按 ⇧⌘R 授权访问 Apple 照片以继续同步";
                bridge.send(true);
            }
            while (true) {
                var reply = bridge.read();
                if (reply.equals("ready")) break;
                if (pending.isEmpty() && reply.matches("album [0-9]+ [0-9]+")) {
                    var counts = reply.split(" ");
                    return "无新增 · 相簿中有 " + counts[1] + " 张照片、" + counts[2] + " 个视频";
                }
                if (reply.equals("no-album")) return "无新增 · 未找到华为手机相簿";
                if (reply.equals("denied")) return "请在系统设置中允许 ScreenMoor 完全访问照片";
                if (reply.equals("authorizing")) progress.accept("请在 macOS 弹窗中允许完全访问照片，以便去重");
                else if (reply.matches("scan [0-9]+ / [0-9]+")) progress.accept("正在核对 Apple 照片 · " + reply.substring(5));
                else if (reply.equals("indexing")) progress.accept("正在核对 Apple 照片中的原件");
                else throw new IOException();
            }
            for (int i=0; i<pending.size(); i++) {
                if (!active.getAsBoolean()) return "同步已暂停";
                var item = pending.get(i);
                if (!library.equals(configuredLibrary(LIBRARY_CONFIG)))
                    return "照片图库路径不可用或已改变，同步已暂停";
                if (Files.getFileStore(ROOT).getUsableSpace() - RESERVE < item.size() ||
                        Files.getFileStore(library).getUsableSpace() - RESERVE < item.size())
                    return "存储空间不足，同步已暂停";
                progress.accept("正在同步到 Apple 照片 · "+(i+1)+" / "+pending.size()+"  ·  新增 "+added);
                var stage = Files.createTempDirectory(ROOT, "stage-v1-" + ProcessHandle.current().pid() + "-",
                        PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
                var file = stage.resolve(item.name());
                try {
                    try { gallery.download(item,file); }
                    catch (IOException e) {
                        if (!active.getAsBoolean() || Thread.currentThread().isInterrupted()) return "同步已暂停";
                        failed++; continue;
                    }
                    if (!active.getAsBoolean()) return "同步已暂停";
                    Files.setLastModifiedTime(file,FileTime.from(item.modified(),TimeUnit.SECONDS));
                    var hash = PhoneGallery.digest(file);
                    var result = "exists";
                    if (!log.confirmed(hash)) {
                        if (!active.getAsBoolean() || !library.equals(configuredLibrary(LIBRARY_CONFIG))) return "同步已暂停";
                        bridge.send(Map.of("path",file.toString(),"video",item.video(),"digest",hash));
                        result = bridge.read();
                    }
                    if ("added".equals(result)) added++;
                    else if ("exists".equals(result)) skipped++;
                    else { failed++; continue; }
                    log.record(key(serial,item),hash);
                } finally {
                    Files.deleteIfExists(file);
                    Files.deleteIfExists(stage);
                }
            }
            var result = "新增 "+added+" 项 · 已有 "+skipped+" 项";
            if (failed > 0) return result + " · 待重试 "+failed+" 项";
            bridge.send(Map.of("path","","video",false,"digest",""));
            var response = bridge.read();
            if (response.matches("album [0-9]+ [0-9]+")) {
                var counts = response.split(" ");
                return result + " · 相簿 " + counts[1] + " 张照片、" + counts[2] + " 个视频";
            }
            return result;
        }
    }

    private static final class Photos implements AutoCloseable {
        final Process child;
        final BufferedReader in;
        final BufferedWriter out;
        Photos() throws IOException {
            var bin = Path.of(System.getProperty("jpackage.app-path", "/nonexistent/ScreenMoor"))
                    .resolveSibling("../../../PuraPhotos").normalize();
            child = new ProcessBuilder(bin.toString()).redirectError(ProcessBuilder.Redirect.DISCARD).start();
            in = child.inputReader(StandardCharsets.UTF_8);
            out = child.outputWriter(StandardCharsets.UTF_8);
        }
        void send(Object data) throws IOException {
            out.write(JSON.writeValueAsString(data)); out.newLine(); out.flush();
        }
        String read() throws Exception {
            var response = new FutureTask<>(in::readLine);
            Thread.startVirtualThread(response);
            var line = response.get(15,TimeUnit.MINUTES);
            if (line == null) throw new IOException();
            return line;
        }
        @Override public void close() {
            try { out.close(); } catch (IOException ignored) {}
            try { if (!child.waitFor(4,TimeUnit.SECONDS)) child.destroyForcibly(); }
            catch (InterruptedException e) { child.destroyForcibly(); Thread.currentThread().interrupt(); }
        }
    }
    private PhotoSync() {}
}
