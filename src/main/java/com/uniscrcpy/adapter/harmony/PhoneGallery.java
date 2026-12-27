package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.HexFormat;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Pattern;

/** HarmonyOS public gallery projection (API 21+). No database access or on-phone staging. */
public final class PhoneGallery {
    private static final String ROOT = "/mnt/data/100/media_fuse/Photo";
    private static final String INDEX = "cd " + ROOT + " && find . -type f -exec stat -c '%s %Y %n' {} + && echo PURA_INDEX_DONE";
    private static final String DISPLAY_INDEX = "cd " + ROOT
            + " && find . -mindepth 2 -maxdepth 2 -type f -printf '%s %T@ %p\\n'"
            + " && echo PURA_INDEX_DONE || echo PURA_INDEX_UNAVAILABLE";
    private static final Pattern ROW = Pattern.compile("([0-9]+) ([0-9]+)(?:\\.[0-9]+)? \\./([^/]+)/([^/]+)");
    private static final Set<String> VIDEOS = Set.of("mp4", "m4v", "mov", "3gp", "mkv", "webm");
    private static final Set<String> PICTURES = Set.of("png","jpeg","jpg","heic","heif","gif","webp","bmp","tif","tiff","dng","avif");
    private final HdcClient hdc;
    private final String serial;

    public PhoneGallery(HdcClient hdc, String serial) {
        this.hdc = hdc;
        this.serial = serial;
    }

    private static boolean valid(String value) {
        return !value.isBlank() && !value.startsWith(".") && !value.contains("/")
                && !value.contains("\\") && !value.contains(":") && value.chars().noneMatch(Character::isISOControl);
    }

    private static String quote(String value) { return "'" + value.replace("'", "'\\''") + "'"; }

    public record Asset(String album, String name, long size, long modified) {
        public Asset {
            if (!valid(album) || !valid(name) || size < 0 || modified < 0)
                throw new IllegalArgumentException("无效的媒体路径");
        }
        private String extension() {
            return name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
        }
        public boolean video() { return VIDEOS.contains(extension()); }
        private String remote() { return ROOT + "/" + album + "/" + name; }
    }

    private static Optional<Asset> parseRow(String row) {
        var m = ROW.matcher(row);
        if (!m.matches()) return Optional.empty();
        try {
            var a = new Asset(m.group(3), m.group(4), Long.parseLong(m.group(1)), Long.parseLong(m.group(2)));
            if (a.size() > 0 && (a.video() || PICTURES.contains(a.extension()))) return Optional.of(a);
        } catch (IllegalArgumentException ignored) {
            // Ignore malformed rows and hidden/unsupported names, never construct a shell command from one.
        }
        return Optional.empty();
    }

    static List<Asset> parse(String listing) throws IOException {
        if (!listing.stripTrailing().endsWith("PURA_INDEX_DONE"))
            throw new IOException("无法列出系统图库，请解锁手机并检查 USB 调试授权");
        return listing.lines().map(PhoneGallery::parseRow).flatMap(Optional::stream)
                .sorted(Comparator.comparingLong(Asset::modified).reversed().thenComparing(Asset::name))
                .toList();
    }

    public List<Asset> list() throws IOException {
        return parse(HdcTransfer.run(hdc, serial, 90, "shell", INDEX));
    }

    // The desktop only displays album/file pairs. Toybox can emit both fields
    // during traversal, avoiding another stat per file. Keep the original index
    // for imports and for devices without the required find format.
    public List<Asset> displayList() throws IOException {
        String listing = HdcTransfer.run(hdc, serial, 90, "shell", DISPLAY_INDEX);
        if (!listing.stripTrailing().endsWith("PURA_INDEX_DONE") || listing.lines()
                .anyMatch(line -> !line.equals("PURA_INDEX_DONE") && !ROW.matcher(line).matches())) {
            return list();
        }
        return parse(listing);
    }

    public static String digest(Path path) throws IOException {
        final MessageDigest h;
        try { h = MessageDigest.getInstance("SHA-256"); }
        catch (NoSuchAlgorithmException e) { throw new IOException(e); }
        try (var input = Files.newInputStream(path)) {
            byte[] buf = new byte[256*1024];
            for (int n; (n=input.read(buf)) != -1;) h.update(buf,0,n);
        }
        return HexFormat.of().formatHex(h.digest());
    }

    static boolean matchesOriginal(Path local, String checksum) throws IOException {
        String response = checksum.strip();
        return response.matches("[a-f0-9]{64}\\s+-") && Files.size(local) > 0
                && digest(local).equals(response.substring(0,64));
    }

    private void receive(Asset item, Path temp) throws IOException {
        HdcTransfer.run(hdc, serial, 600, "file", "recv", item.remote(), temp.toString());
        if (!Files.isRegularFile(temp, LinkOption.NOFOLLOW_LINKS) || Files.size(temp) == 0)
            throw new IOException("未收到完整的原件，请刷新图库");
        if (Files.size(temp) != item.size()) {
            // The media projection can expose stale sizes in find, even for a complete HDC copy.
            // Read the public original independently. A truncated copy must never pass on size alone.
            String source = "'" + item.remote().replace("'", "'\\''") + "'";
            String checksum = HdcTransfer.run(hdc, serial, 600, "shell", "sha256sum < " + source);
            if (!matchesOriginal(temp, checksum))
                throw new IOException("原件与下载内容不一致，请刷新图库");
        }
    }

    public void download(Asset item, Path destination) throws IOException {
        var local = destination.toAbsolutePath().normalize();
        if (Files.exists(local, LinkOption.NOFOLLOW_LINKS)) throw new TransferConflict("目标文件已存在，请另选名称");
        Path staging = Files.createTempFile(local.getParent(), ".puralink-", ".part");
        try {
            receive(item, staging);
            if (Thread.currentThread().isInterrupted()) throw new IOException("操作已取消");
            Files.move(staging, local);
        } finally {
            Files.deleteIfExists(staging);
        }
    }

    public void upload(Path localFile, String album) throws IOException {
        upload(localFile, album, null);
    }

    public void upload(Path localFile, String album, String targetName) throws IOException {
        if (album == null || !valid(album)) throw new IOException("相册名称无效");
        Path local = localFile.toAbsolutePath().normalize();
        if (!Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(local))
            throw new IOException("图片文件无效");
        String source = local.getFileName().toString();
        String name = targetName == null ? source : targetName;
        String extension = name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
        if (!valid(name) || !PICTURES.contains(extension) || !source.toLowerCase(Locale.ROOT).endsWith("." + extension)) throw new IOException("只支持图片文件");
        String directory = ROOT + "/" + album;
        String remote = directory + "/" + name;
        String state = HdcTransfer.run(hdc, serial, 60, "shell", "if [ -d " + quote(directory)
                + " ]; then printf D; else mkdir -p " + quote(directory) + " && printf D; fi").strip();
        if (!state.equals("D")) throw new IOException("无法创建手机相册");
        String existing = HdcTransfer.run(hdc, serial, 60, "shell", "if [ -e " + quote(remote)
                + " ]; then printf E; else printf X; fi").strip();
        if (!existing.equals("X")) throw new TransferConflict("手机上已有同名图片");
        HdcTransfer.run(hdc, serial, 600, "file", "send", local.toString(), remote);
        boolean interrupted = Thread.interrupted();
        try {
            String size = HdcTransfer.run(hdc, serial, 60, "shell", "stat -c %s " + quote(remote)).strip();
            if (!size.equals(Long.toString(Files.size(local)))) throw new IOException("上传图片大小校验失败");
        } finally {
            if (interrupted) Thread.currentThread().interrupt();
        }
    }
}
