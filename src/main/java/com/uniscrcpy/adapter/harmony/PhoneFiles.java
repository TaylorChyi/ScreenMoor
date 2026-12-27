package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.file.*;
import java.util.ArrayList;
import java.util.List;

/** File access confined to the phone's public Docs directory. */
public final class PhoneFiles {
    public static final String ROOT = "/storage/media/100/local/files/Docs";
    public record Entry(String name, boolean directory, long size) { }

    private final HdcClient hdc;
    private final String serial;
    private final MtpAccess mtp;

    public PhoneFiles(HdcClient hdc, String serial) {
        this(hdc, serial, MtpAccess.SHARED);
    }

    PhoneFiles(HdcClient hdc, String serial, MtpAccess mtp) {
        this.hdc = java.util.Objects.requireNonNull(hdc);
        this.mtp = mtp;
        if (serial == null || !serial.matches("[a-zA-Z0-9.:_-]+")) throw new IllegalArgumentException("设备标识无效");
        this.serial = serial;
    }

    public static void connectionChanged() { MtpAccess.SHARED.detach(); }

    private static String path(String value) throws IOException {
        if (value == null || !value.startsWith(ROOT) || !(value.equals(ROOT) || value.startsWith(ROOT + "/")))
            throw new IOException("路径不在文档目录内");
        String[] parts = value.substring(ROOT.length()).split("/", -1);
        for (int i = 1; i < parts.length; i++) {
            String p = parts[i];
            if (p.isEmpty() || p.equals(".") || p.equals("..") || p.indexOf('\n') >= 0 || p.indexOf('\r') >= 0 || p.indexOf('\0') >= 0)
                throw new IOException("文档路径无效");
        }
        return value;
    }

    private static String quote(String s) { return "'" + s.replace("'", "'\\''") + "'"; }

    private String run(int seconds, String... args) throws IOException {
        return HdcTransfer.run(hdc, serial, seconds, args);
    }

    private String shell(String command) throws IOException { return run(60, "shell", command).trim(); }

    private String info(String absolute) throws IOException {
        path(absolute);
        String cur = ROOT;
        String[] parts = absolute.substring(ROOT.length()).split("/", -1);
        for (int i = 0; i < parts.length; i++) {
            if (i > 0) cur += "/" + parts[i];
            String type = shell("if [ -L " + quote(cur) + " ]; then printf L; elif [ -d " + quote(cur) + " ]; then printf D; elif [ -f " + quote(cur) + " ]; then printf F; else printf X; fi");
            if (type.equals("L")) throw new IOException("不允许访问符号链接");
            if (type.equals("X")) return "X";
            if (!type.equals("D") && !type.equals("F")) throw new IOException("无法确认文件状态");
            if (i == parts.length - 1) return type;
            if (!type.equals("D")) throw new IOException("文档路径不是文件夹");
        }
        throw new IOException("文档路径无效");
    }

    private long size(String absolute) throws IOException {
        String raw = shell("stat -c %s " + quote(absolute));
        try { return Long.parseLong(raw); }
        catch (NumberFormatException e) { throw new IOException("无法读取文件大小"); }
    }

    private static StringBuilder enterFolder(String folder) throws IOException {
        path(folder);
        // Check each component from its verified parent in a single shell. Never
        // follow a symlink, even in a cached folder that has since been replaced.
        StringBuilder command = new StringBuilder();
        for (String part : folder.substring(ROOT.length()).split("/", -1)) {
            String target = quote(part.isEmpty() ? ROOT : "./" + part);
            command.append("[ ! -L ").append(target).append(" ] && cd ").append(target)
                    .append(" || { echo PURA_FOLDER_ERROR; exit 1; }; ");
        }
        return command;
    }

    public List<Entry> list(String folder) throws IOException {
        StringBuilder command = enterFolder(folder);
        // The MTP root can also contain galleries and omit public directories.
        // Keep the Docs root authoritative and verify each subfolder is public.
        if (!ROOT.equals(folder)) {
            List<Entry> entries = mtp.attempt(hdc, serial, device -> device.list(relative(folder)));
            if (entries != null) {
                // Firmware can silently omit public entries or add virtual folders.
                // Check the direct, non-hidden regular file/directory count without
                // transferring names twice. Mismatches fall through to the Docs list.
                String count = shell(command + "find . -mindepth 1 -maxdepth 1 ! -name '.*' "
                        + "\\( -type f -o -type d \\) -printf 1 | wc -c");
                if (count.equals(Integer.toString(entries.size()))) return entries;
            }
        }
        command.append("find . -mindepth 1 -maxdepth 1 -printf '%P|%M|%s\\n' && echo PURA_FOLDER_DONE");
        String raw = run(60, "shell", command.toString()).replace("\r\n", "\n");
        String end = "PURA_FOLDER_DONE\n";
        if (!raw.endsWith(end)) throw new IOException("无法读取文件夹，请检查路径和 USB 连接");
        raw = raw.substring(0, raw.length() - end.length());
        if (raw.isEmpty()) return List.of();
        List<Entry> entries = new ArrayList<>();
        for (String line : raw.split("\n")) {
            if (line.isEmpty()) continue;
            int sizeSep = line.lastIndexOf('|');
            int modeSep = line.lastIndexOf('|', sizeSep - 1);
            if (modeSep < 1 || sizeSep <= modeSep + 1) throw new IOException("文档列表格式无效");
            String name = line.substring(0, modeSep);
            if (name.contains("/") || name.startsWith(".")) continue;
            path(folder + "/" + name);
            String mode = line.substring(modeSep + 1, sizeSep);
            if (mode.isEmpty() || mode.charAt(0) == 'l') continue; // never follow links
            boolean directory = mode.charAt(0) == 'd';
            if (!directory && mode.charAt(0) != '-') continue;
            long bytes;
            try { bytes = Long.parseLong(line.substring(sizeSep + 1).trim()); }
            catch (NumberFormatException e) { throw new IOException("文档列表格式无效"); }
            entries.add(new Entry(name, directory, directory ? 0 : bytes));
        }
        return entries;
    }

    // Verify all parents and the leaf in one HDC invocation, independent of depth.
    public String fileVersion(String remote) throws IOException {
        path(remote);
        int slash = remote.lastIndexOf('/');
        String leaf = quote("./" + remote.substring(slash + 1));
        String stamp = shell(enterFolder(remote.substring(0, slash))
                .append("[ ! -L ").append(leaf).append(" ] && [ -f ").append(leaf)
                .append(" ] && stat -c '%s|%i|%y|%z' ").append(leaf).toString());
        if (!stamp.matches("[0-9]+[|][0-9]+[|][^|]+[|][^|]+"))
            throw new IOException("无法确认文档文件状态");
        return stamp;
    }

    private static String relative(String absolute) {
        return absolute.substring(ROOT.length() + 1);
    }

    private byte[] partial(String remote, long size, long offset, int count, boolean whole) throws IOException {
        return mtp.attempt(hdc, serial, device -> {
            // A 32-bit device can still serve the beginning of a very large video.
            // Never cast an out-of-range offset or restart an explicit download at 4 GiB.
            if (!device.supports(offset, count) || (whole && !device.supports(0, size))) return null;
            int handle = device.file(relative(remote), size);
            return device.read(handle, offset, count);
        });
    }

    public void readRange(String remote, String version, long offset, int count, Path local) throws IOException {
        path(remote);
        if (version == null || version.length() > 256 || !version.matches("[0-9]+[|][0-9]+[|][^|\\r\\n]+[|][^|\\r\\n]+"))
            throw new IOException("文件版本无效");
        long size;
        try { size = Long.parseLong(version.substring(0, version.indexOf('|'))); }
        catch (NumberFormatException e) { throw new IOException("文件版本无效"); }
        if (offset < 0 || count <= 0 || count > 2 * 1024 * 1024 || offset > size - count)
            throw new IOException("文件读取范围无效");

        byte[] data = partial(remote, size, offset, count, false);
        if (data != null) {
            // Revalidate the precise Docs path and version before exposing any bytes.
            if (!version.equals(fileVersion(remote))) throw new IOException("文件已更改，请刷新后重试");
            Files.createFile(local);
            try { Files.write(local, data, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS); }
            catch (IOException e) { Files.deleteIfExists(local); throw e; }
            return;
        }
        // HDC fallback only pulls this block. The phone also expires it on cable removal.
        int slash = remote.lastIndexOf('/');
        String leaf = quote("./" + remote.substring(slash + 1));
        String block = "/data/local/tmp/screenmoor-" + java.util.UUID.randomUUID() + ".part";
        String verify = "[ ! -L " + leaf + " ] && [ -f " + leaf
                + " ] && [ \"$(stat -c '%s|%i|%y|%z' " + leaf + ")\" = " + quote(version) + " ] || exit 1; ";
        String command = enterFolder(remote.substring(0, slash)) + verify
                + "set -- $(stat -f -c '%a %S' /data/local/tmp); "
                // The device shell can use signed 32-bit arithmetic. Compare free blocks.
                + "[ $# -eq 2 ] && [ $2 -gt 0 ] && [ $1 -gt $((" + (count + 64L * 1024 * 1024)
                + " / $2)) ] || exit 1; "
                + "umask 077; (set -C; : > " + block + ") || exit 1; "
                + "trap 'rm -f " + block + "' EXIT HUP TERM; "
                + "dd if=" + leaf + " of=" + block + " bs=65536 iflag=skip_bytes,count_bytes skip=" + offset
                + " count=" + count + " status=none || exit 1; " + verify
                + "[ \"$(stat -c %s " + block + ")\" = " + count + " ] || exit 1; echo SM_READY; "
                + "i=0; while [ -e " + block + " ] && [ $i -lt 60 ]; do sleep 0.25; i=$((i+1)); done";
        // Reserve the name exclusively in the Swift host's private temporary directory.
        Files.createFile(local);
        try {
            HdcTransfer.withReadyBlock(hdc, serial, command, () -> {
                try { run(10, "file", "recv", block, local.toString()); }
                finally { run(3, "shell", "rm -f " + block); }
            });
            if (!Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS) || Files.size(local) != count)
                throw new IOException("手机返回的数据不完整");
        } catch (IOException e) {
            Files.deleteIfExists(local);
            throw e;
        }
    }

    public void download(String remote, Path newLocalFile) throws IOException {
        readFile(remote, newLocalFile, Long.MAX_VALUE);
    }

    public String readFile(String remote, Path newLocalFile, long limit) throws IOException {
        String version = fileVersion(remote);
        long bytes;
        try { bytes = Long.parseLong(version.substring(0, version.indexOf('|'))); }
        catch (NumberFormatException e) { throw new IOException("无法读取文件大小"); }
        if (bytes > limit) throw new IOException("文件过大，请先存到 Mac 再查看");
        Path local = newLocalFile.toAbsolutePath().normalize();
        if (Files.exists(local, LinkOption.NOFOLLOW_LINKS)) throw new IOException("本地已有同名文件");
        Path parent = local.getParent();
        if (!Files.isDirectory(parent, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(parent)) throw new IOException("本地文件夹无效");
        if (Files.getFileStore(parent).getUsableSpace() < bytes) throw new IOException("Mac 可用空间不足");
        Path temp = Files.createTempFile(parent, ".phone-download-", ".part");
        try {
            if (!copyViaMtp(remote, bytes, temp)) {
                if (Thread.currentThread().isInterrupted()) throw new IOException("操作已取消");
                Files.write(temp, new byte[0], StandardOpenOption.TRUNCATE_EXISTING, LinkOption.NOFOLLOW_LINKS);
                run(600, "file", "recv", remote, temp.toString());
            }
            if (!Files.isRegularFile(temp, LinkOption.NOFOLLOW_LINKS) || Files.size(temp) != bytes
                    || !version.equals(fileVersion(remote))) throw new IOException("下载文件已改变，请重试");
            Files.move(temp, local); // default move refuses an existing destination
            return version;
        } finally { Files.deleteIfExists(temp); }
    }

    private boolean copyViaMtp(String remote, long size, Path temp) throws IOException {
        try (var out = Files.newOutputStream(temp)) {
            for (long offset = 0; offset < size;) {
                if (Thread.currentThread().isInterrupted()) throw new IOException("操作已取消");
                int count = (int)Math.min(MtpDevice.BLOCK, size - offset);
                byte[] data = partial(remote, size, offset, count, true);
                if (data == null) return false;
                out.write(data);
                offset += count;
                TransferMeter.progress(offset);
            }
            return true;
        }
    }

    public void upload(Path localFile, String absoluteRemoteFolder) throws IOException {
        upload(localFile,absoluteRemoteFolder,null);
    }

    private void upload(Path localFile, String absoluteRemoteFolder, String targetName) throws IOException {
        String folder = path(absoluteRemoteFolder);
        if (!info(folder).equals("D")) throw new IOException("文档文件夹不存在");
        Path local = localFile.toAbsolutePath().normalize();
        if (!Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(local)) throw new IOException("本地文件无效");
        String name = targetName == null ? local.getFileName().toString() : targetName;
        if (name.isBlank() || name.equals(".") || name.equals("..") || name.indexOf('/') >= 0 || name.indexOf('\n') >= 0 || name.indexOf('\r') >= 0) throw new IOException("文件名无效");
        String dest = folder + "/" + name;
        if (!info(dest).equals("X")) throw new TransferConflict("手机上已有同名文件");
        // Public media storage rejects shell rename for HDC-created files on some devices.
        // HDC can create the destination directly; verify absence first and validate afterward.
        run(600, "file", "send", local.toString(), dest);
        long bytes = Files.size(local);
        // A cancel can arrive after the full send exits. Verify that case and
        // count the committed file before restoring the cancellation flag.
        boolean interrupted = Thread.interrupted();
        try {
            if (!info(dest).equals("F") || size(dest) != bytes)
                throw new IOException("上传文件大小校验失败");
        } finally {
            if (interrupted) Thread.currentThread().interrupt();
        }
        TransferMeter.uploaded(bytes);
    }

    public void uploadTree(Path local, String absoluteRemoteFolder) throws IOException {
        uploadTree(local.toAbsolutePath().normalize(), absoluteRemoteFolder, 0, null, false);
    }

    public void uploadNewTree(Path local, String folder, String targetName) throws IOException {
        uploadTree(local.toAbsolutePath().normalize(), folder, 0, targetName, true);
    }

    private void uploadTree(Path local, String absoluteRemoteFolder, int depth, String targetName, boolean exclusive) throws IOException {
        if (depth > 128 || local.getFileName() == null) throw new IOException("本地目录层级无效");
        if (Files.isSymbolicLink(local) || (!Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS)
                && !Files.isDirectory(local, LinkOption.NOFOLLOW_LINKS))) throw new IOException("本地文件无效");
        if (Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS)) { upload(local, absoluteRemoteFolder, targetName); return; }
        String name = targetName == null ? local.getFileName().toString() : targetName;
        if (name.isEmpty() || name.equals(".") || name.equals("..") || name.contains("/") || name.contains("\\")
                || name.indexOf('\n') >= 0 || name.indexOf('\r') >= 0) throw new IOException("文件夹名称无效");
        String target = path(absoluteRemoteFolder) + "/" + name;
        String state = info(target);
        if (state.equals("X")) {
            createDirectory(absoluteRemoteFolder, name);
        } else if (exclusive || !state.equals("D")) throw new TransferConflict("手机上已有同名文件或文件夹");
        try (var stream = Files.newDirectoryStream(local)) {
            for (Path child : stream) {
                if (!child.getFileName().toString().startsWith(".")) uploadTree(child, target, depth + 1, null, exclusive);
            }
        }
    }

    public void createDirectory(String absoluteParent, String name) throws IOException {
        String parent = path(absoluteParent);
        if (!info(parent).equals("D")) throw new IOException("文档文件夹不存在");
        String child = path(parent + "/" + name);
        if (!info(child).equals("X")) throw new IOException("手机上已有同名文件或文件夹");
        run(60, "shell", "mkdir " + quote(child));
        if (!info(child).equals("D")) throw new IOException("新建文件夹失败");
    }

    public void move(String source, String destination) throws IOException {
        relocate(source, destination, false);
    }

    /** A receipt is issued only for a regular file or a currently empty directory. */
    public String undoVersion(String absolute) {
        try {
            String item = path(absolute);
            String type = info(item);
            if (!type.equals("F") && !type.equals("D")) return null;
            if (type.equals("D") && !emptyDirectory(item)) return null;
            String stamp = shell("stat -c '%s|%i|%y|%z' " + quote(item));
            return stamp.matches("[0-9]+[|][0-9]+[|][^|]+[|][^|]+") ? type + "|" + stamp : null;
        } catch (IOException unavailable) {
            // A completed move remains successful even if its undo proof is unavailable.
            return null;
        }
    }

    private boolean emptyDirectory(String path) throws IOException {
        // A failed directory listing must not look like proof that the directory is empty.
        return shell("first=$(find " + quote(path) + " -mindepth 1 -maxdepth 1 -print -quit)"
                + " && [ -z \"$first\" ] && printf EMPTY").equals("EMPTY");
    }

    /** Undo the exact moved object only if its identity and original free slot still match. */
    public void undoMove(String moved, String original, String expectedVersion) throws IOException {
        String source = path(moved), destination = path(original);
        if (expectedVersion == null || expectedVersion.length() > 256
                || !expectedVersion.matches("[FD][|][0-9]+[|][0-9]+[|][^|\\r\\n]+[|][^|\\r\\n]+"))
            throw new IOException("撤销版本无效");
        String type = expectedVersion.substring(0,1);
        if (!type.equals(info(source)) || !info(destination).equals("X"))
            throw new IOException("文件已改变，无法撤销");
        if (type.equals("D") && !emptyDirectory(source))
            throw new IOException("文件夹已有内容，无法撤销");
        if (!expectedVersion.equals(undoVersion(source)))
            throw new IOException("文件已改变，无法撤销");
        String parent = destination.substring(0, destination.lastIndexOf('/'));
        if (!info(parent).equals("D")) throw new IOException("原文件夹不存在");
        // Recheck at the point of the move. A different item must never be relocated.
        String stamp = quote(expectedVersion.substring(2));
        String shell = "src=" + quote(source) + "; dst=" + quote(destination) + "; "
                + "[ ! -L \"$src\" ] && [ ! -e \"$dst\" ] && [ ! -L \"$dst\" ] "
                + "&& [ \"$(stat -c '%s|%i|%y|%z' \"$src\")\" = " + stamp + " ] "
                + (type.equals("D") ? "&& [ -d \"$src\" ] && first=$(find \"$src\" -mindepth 1 -maxdepth 1 -print -quit) && [ -z \"$first\" ] "
                    : "&& [ -f \"$src\" ] ")
                + "&& mv -n \"$src\" \"$dst\" && [ ! -e \"$src\" ] && printf OK";
        if (!run(60,"shell",shell).strip().equals("OK") || !info(source).equals("X")
                || !info(destination).equals(type))
            throw new IOException("文件已改变，无法撤销");
    }

    public void copy(String source, String destination) throws IOException {
        relocate(source, destination, true);
    }

    private void relocate(String absoluteSource, String absoluteDestination, boolean copy) throws IOException {
        String source = path(absoluteSource);
        String destination = path(absoluteDestination);
        String sourceType = info(source);
        if (!sourceType.equals("F") && !sourceType.equals("D")) throw new IOException("手机文件不存在");
        if (sourceType.equals("D") && (destination.equals(source) || destination.startsWith(source + "/")))
            throw new IOException("目标不能在源文件夹内");
        if (!info(destination).equals("X")) throw new IOException("手机上已有同名文件或文件夹");
        String parent = destination.substring(0, destination.lastIndexOf('/'));
        if (!info(parent).equals("D")) throw new IOException("目标文件夹不存在");
        if (copy) {
            // Stage beside the destination. Never merge trees or expose an incomplete copy.
            String script = "src=" + quote(source) + "; dir=" + quote(parent)
                    + "; name=" + quote(destination.substring(parent.length() + 1)) + "; " + """
                    set -f
                    usage=$(du -sk "$src") || exit 1
                    set -- $usage
                    needed=$1
                    set -- $(df -kP "$dir" | tail -1)
                    # HarmonyOS may hide statfs on Docs. Check the backing user data volume.
                    case "$4" in ''|*[!0-9]*) set -- $(df -kP /data/local/tmp | tail -1);; esac
                    case "$4" in ''|*[!0-9]*) exit 1;; esac
                    [ "$4" -gt "$needed" ] || { printf SPACE; exit 0; }
                    tmp=$(mktemp -d "$dir/.screenmoor.XXXXXXXX") || exit 1
                    trap 'rm -rf "$tmp"' EXIT
                    trap 'exit 1' HUP INT TERM
                    cp -RP "$src" "$tmp/$name" 2>/dev/null &&
                    mv -n "$tmp/$name" "$dir/" &&
                    [ ! -e "$tmp/$name" ] && printf OK
                    """;
            String result = run(600, "shell", script).strip();
            if (result.equals("SPACE")) throw new IOException("手机可用空间不足");
            if (!result.equals("OK") || !info(destination).equals(sourceType))
                throw new IOException("复制文件失败");
            return;
        }
        run(60, "shell", "mv -n " + quote(source) + " " + quote(destination));
        if (!info(source).equals("X") || !info(destination).equals(sourceType))
            throw new IOException("移动文件失败");
    }

    public void deleteFile(String absoluteFile) throws IOException {
        String file = path(absoluteFile);
        if (!info(file).equals("F")) throw new IOException("只允许删除普通文件");
        run(60, "shell", "rm " + quote(file));
        if (!info(file).equals("X")) throw new IOException("删除文件失败");
    }

    public void downloadTree(String absoluteRemote, Path local) throws IOException {
        downloadTree(absoluteRemote, local, 0);
    }

    private void downloadTree(String absoluteRemote, Path local, int depth) throws IOException {
        if (depth > 128) throw new IOException("手机目录层级过深");
        String remote = path(absoluteRemote);
        String type = info(remote);
        if (type.equals("F")) { download(remote, local); return; }
        if (!type.equals("D")) throw new IOException("手机文件不存在");
        Path target = local.toAbsolutePath().normalize();
        if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
            if (!Files.isDirectory(target, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(target))
                throw new IOException("本地已有同名文件");
        } else Files.createDirectory(target);
        for (Entry entry : list(remote)) downloadTree(remote + "/" + entry.name(), target.resolve(entry.name()), depth + 1);
    }
}
