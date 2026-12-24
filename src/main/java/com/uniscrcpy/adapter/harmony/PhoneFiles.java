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

    public PhoneFiles(HdcClient hdc, String serial) {
        this.hdc = java.util.Objects.requireNonNull(hdc);
        if (serial == null || !serial.matches("[a-zA-Z0-9.:_-]+")) throw new IllegalArgumentException("设备标识无效");
        this.serial = serial;
    }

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

    public List<Entry> list(String absoluteFolder) throws IOException {
        String folder = path(absoluteFolder);
        // Check each component from its verified parent in a single shell. Never
        // follow a symlink, even in a cached folder that has since been replaced.
        StringBuilder command = new StringBuilder();
        for (String part : folder.substring(ROOT.length()).split("/", -1)) {
            String target = quote(part.isEmpty() ? ROOT : "./" + part);
            command.append("[ ! -L ").append(target).append(" ] && cd ").append(target)
                    .append(" || { echo PURA_FOLDER_ERROR; exit 1; }; ");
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

    public void download(String absoluteRemoteFile, Path newLocalFile) throws IOException {
        String remote = path(absoluteRemoteFile);
        if (!info(remote).equals("F")) throw new IOException("文档文件不存在或不是普通文件");
        Path local = newLocalFile.toAbsolutePath().normalize();
        if (Files.exists(local, LinkOption.NOFOLLOW_LINKS)) throw new IOException("本地已有同名文件");
        Path parent = local.getParent();
        if (!Files.isDirectory(parent, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(parent)) throw new IOException("本地文件夹无效");
        Path temp = Files.createTempFile(parent, ".phone-download-", ".part");
        try {
            run(600, "file", "recv", remote, temp.toString());
            if (Files.isSymbolicLink(temp) || Files.size(temp) != size(remote)) throw new IOException("下载文件大小校验失败");
            Files.move(temp, local); // default move refuses an existing destination
        } finally { Files.deleteIfExists(temp); }
    }

    public void upload(Path localFile, String absoluteRemoteFolder) throws IOException {
        String folder = path(absoluteRemoteFolder);
        if (!info(folder).equals("D")) throw new IOException("文档文件夹不存在");
        Path local = localFile.toAbsolutePath().normalize();
        if (!Files.isRegularFile(local, LinkOption.NOFOLLOW_LINKS) || Files.isSymbolicLink(local)) throw new IOException("本地文件无效");
        String name = local.getFileName().toString();
        if (name.equals(".") || name.equals("..") || name.indexOf('/') >= 0 || name.indexOf('\n') >= 0 || name.indexOf('\r') >= 0) throw new IOException("文件名无效");
        String dest = folder + "/" + name;
        if (!info(dest).equals("X")) throw new IOException("手机上已有同名文件");
        // Public media storage rejects shell rename for HDC-created files on some devices.
        // HDC can create the destination directly; verify absence first and validate afterward.
        run(600, "file", "send", local.toString(), dest);
        if (!info(dest).equals("F") || size(dest) != Files.size(local))
            throw new IOException("上传文件大小校验失败");
    }

    public void createDirectory(String absoluteParent, String name) throws IOException {
        String parent = path(absoluteParent);
        if (!info(parent).equals("D")) throw new IOException("文档文件夹不存在");
        String child = path(parent + "/" + name);
        if (!info(child).equals("X")) throw new IOException("手机上已有同名文件或文件夹");
        run(60, "shell", "mkdir " + quote(child));
        if (!info(child).equals("D")) throw new IOException("新建文件夹失败");
    }

    public void move(String absoluteSource, String absoluteDestination) throws IOException {
        String source = path(absoluteSource);
        String destination = path(absoluteDestination);
        String sourceType = info(source);
        if (!sourceType.equals("F") && !sourceType.equals("D")) throw new IOException("手机文件不存在");
        if (sourceType.equals("D") && (destination.equals(source) || destination.startsWith(source + "/")))
            throw new IOException("不能把文件夹移动到自身内部");
        if (info(destination).equals("X")) {
            String parent = destination.substring(0, destination.lastIndexOf('/'));
            if (!info(parent).equals("D")) throw new IOException("目标文件夹不存在");
        } else throw new IOException("手机上已有同名文件或文件夹");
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
}
