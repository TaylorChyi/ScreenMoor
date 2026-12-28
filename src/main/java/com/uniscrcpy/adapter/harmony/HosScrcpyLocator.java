// Modified by ScreenMoor to verify and install versioned device components.
package com.uniscrcpy.adapter.harmony;

import com.uniscrcpy.util.Platform;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.file.Path;
import java.util.List;
import java.util.Optional;

/**
 * 定位随应用提供的 hosScrcpy jar，并在使用前核对版本化缓存中的内容。
 *
 * @Author: taxiao
 * WeChat：他晓
 * CSDN:http://blog.csdn.net/yin13753884368/article
 * Github:https://github.com/taxiao213
 */

public final class HosScrcpyLocator {

    private static final Logger log = LoggerFactory.getLogger(HosScrcpyLocator.class);
    /** 内置 jar 版本；升级时同步替换 src/main/resources/lib/ 下的文件。 */
    static final String BUNDLED_JAR = "hosScrcpy-1.0.20-beta.jar";
    private static volatile Path cached;

    private HosScrcpyLocator() {
    }

    public static Optional<Path> locate() {
        Path hit = cached;
        if (hit != null && hit.startsWith(Platform.userHomeDir().resolve("tools")) &&
                java.nio.file.Files.isRegularFile(hit, java.nio.file.LinkOption.NOFOLLOW_LINKS)) return Optional.of(hit);
        synchronized (HosScrcpyLocator.class) {
            if (cached == null || !cached.startsWith(Platform.userHomeDir().resolve("tools")) ||
                    !java.nio.file.Files.isRegularFile(cached, java.nio.file.LinkOption.NOFOLLOW_LINKS))
                cached = extractBundled().orElse(null);
            return Optional.ofNullable(cached);
        }
    }

    /** 从应用资源提取到按内容分隔的缓存。 */
    static Optional<Path> extractBundled() {
        try {
            Path target = ComponentCache.install(Platform.userHomeDir().resolve("tools"), "hos-scrcpy",
                    List.of(new ComponentCache.Part(BUNDLED_JAR,
                            () -> HosScrcpyLocator.class.getResourceAsStream("/lib/" + BUNDLED_JAR), false)),
                    BUNDLED_JAR);
            log.info("hosScrcpy component ready: {}", target);
            return Optional.of(target);
        } catch (IOException e) {
            log.warn("bundled hosScrcpy unavailable: {}", e.toString());
            return Optional.empty();
        }
    }

    /** 内置 jar 提取失败时的用户指引（打包异常的提示，正常不会走到）。 */
    public static String guidance() {
        return "内置 hosScrcpy jar 提取失败，安装包可能已损坏，请重新下载安装。";
    }
}
