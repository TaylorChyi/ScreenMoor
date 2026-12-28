// Modified by ScreenMoor to verify and install versioned device components.
package com.uniscrcpy.adapter.harmony;

import com.uniscrcpy.util.Platform;
import com.uniscrcpy.util.ProcessRunner;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.TimeUnit;

/**
 * hdc 定位。只使用随应用提供的 hdc 与 libusb，并核对版本化缓存中的内容。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class HdcLocator {

    private static final Logger log = LoggerFactory.getLogger(HdcLocator.class);
    private static volatile Path cached;

    private HdcLocator() {
    }

    public static synchronized Path locate() {
        Path hit = cached;
        if (hit != null && hit.startsWith(Platform.userHomeDir().resolve("tools")) && Files.isExecutable(hit)) {
            return hit;
        }
        hit = extractBundled();
        if (hit == null) {
            throw new IllegalStateException("内置 hdc 提取失败，安装包可能已损坏，请重新下载安装。");
        }
        cached = hit;
        return hit;
    }

    /** 将 hdc 与匹配的 libusb 作为一组安装，避免另一个进程读到半写入的组件。 */
    static Path extractBundled() {
        String platformDir = Platform.platformDir();
        String executable = Platform.hdcExecutableName();
        String library = Platform.libusbLibraryName();
        try {
            Path hdc = ComponentCache.install(Platform.userHomeDir().resolve("tools"), "hdc-" + platformDir,
                    List.of(new ComponentCache.Part(executable,
                                    () -> HdcLocator.class.getResourceAsStream("/hdc/" + platformDir + "/" + executable), true),
                            new ComponentCache.Part(library,
                                    () -> HdcLocator.class.getResourceAsStream("/hdc/" + platformDir + "/" + library), false)),
                    executable);
            if (!verify(hdc)) throw new IOException("hdc cannot run from cache");
            log.info("hdc component ready: {}", hdc);
            return hdc;
        } catch (IOException e) {
            log.warn("bundled hdc unavailable: {}", e.toString());
            return null;
        }
    }

    /** macOS 上 hdc 依赖同目录 libusb_shared.dylib；验证可执行性。 */
    public static boolean verify(Path hdc) {
        ProcessRunner.Result r = ProcessRunner.run(List.of(hdc.toString(), "-v"), 15, TimeUnit.SECONDS);
        return r.ok() && !r.output().isBlank();
    }
}
