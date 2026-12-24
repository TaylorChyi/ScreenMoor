package com.uniscrcpy.adapter.harmony;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

/** HDC exits with status zero on some failures. Never log arguments, listings or file names. */
final class HdcTransfer {
    private static final Pattern FAILURE = Pattern.compile("(?im)^\\s*\\[(fail|error)\\]");

    static String run(HdcClient hdc, String serial, int seconds, String... args) throws IOException {
        if (!serial.matches("[a-zA-Z0-9.:_-]+")) throw new IOException("设备标识无效");
        var command = new ArrayList<>(List.of(hdc.hdcPath().toString(), "-t", serial));
        command.addAll(List.of(args));
        Process process = new ProcessBuilder(command).redirectErrorStream(true).start();
        var input = process.getInputStream();
        try {
            // Drain while the process runs, including long directory listings and progress output.
            var read = new FutureTask<>(() -> new String(input.readAllBytes(), StandardCharsets.UTF_8));
            Thread.startVirtualThread(read);
            if (!process.waitFor(seconds, TimeUnit.SECONDS)) throw new IOException("连接超时，请检查 USB");
            String out = read.get(5, TimeUnit.SECONDS);
            if (process.exitValue() != 0 || FAILURE.matcher(out).find())
                throw new IOException("手机拒绝访问或连接已断开");
            return out;
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IOException("操作已取消", e);
        } catch (java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) {
            throw new IOException("未收到设备响应", e);
        } finally {
            if (process.isAlive()) process.destroyForcibly();
            input.close();
        }
    }

    private HdcTransfer() {}
}
