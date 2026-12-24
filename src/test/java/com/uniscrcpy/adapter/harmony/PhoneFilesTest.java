package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.HexFormat;

/** Standalone USB smoke test; only touches its own unique file in Docs/Download. */
public final class PhoneFilesTest {
    public static void main(String[] args) throws Exception {
        if (args.length != 2) throw new IllegalArgumentException("hdc path and serial required");
        PhoneFiles files = new PhoneFiles(new HdcClient(Path.of(args[0])), args[1]);
        Path work = Path.of("target/files-test").toAbsolutePath();
        Files.createDirectories(work);
        String name = "phone-files-" + java.util.UUID.randomUUID() + " 中文 空格.txt";
        Path source = work.resolve(name);
        Path received = work.resolve("received-" + name);
        String folder = PhoneFiles.ROOT + "/Download";
        String remote = folder + "/" + name;
        Files.writeString(source, "PhoneFiles temporary smoke test\n");
        try {
            expectFailure(() -> files.list(PhoneFiles.ROOT + "/../outside"));
            files.upload(source, folder);
            if (files.list(folder).stream().noneMatch(e -> e.name().equals(name) && e.size() == 32))
                throw new AssertionError("uploaded entry absent");
            expectFailure(() -> files.upload(source, folder));
            files.download(remote, received);
            expectFailure(() -> files.download(remote, received));
            byte[] a = MessageDigest.getInstance("SHA-256").digest(Files.readAllBytes(source));
            byte[] b = MessageDigest.getInstance("SHA-256").digest(Files.readAllBytes(received));
            if (!java.util.Arrays.equals(a, b)) throw new AssertionError("hash mismatch");
            System.out.println("PhoneFiles USB smoke: PASS, bytes=" + Files.size(source) + ", sha256=" + HexFormat.of().formatHex(a));
        } finally {
            String quoted = "'" + remote.replace("'", "'\\''") + "'";
            new ProcessBuilder(args[0], "-t", args[1], "shell", "rm -f " + quoted).start().waitFor();
            Files.deleteIfExists(source);
            Files.deleteIfExists(received);
        }
    }

    private static void expectFailure(Action action) throws Exception {
        try { action.run(); throw new AssertionError("expected failure"); }
        catch (IOException expected) { /* expected */ }
    }
    private interface Action { void run() throws Exception; }
}
